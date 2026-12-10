<#
.SYNOPSIS
    Sets up a Windows host: optional features, winget packages, registry/service/app/network/Defender hardening and tweaks, and the O&O ShutUp10++ import.

.DESCRIPTION
    What it sets is listed in the configuration section of this script, a port
    of the WinUtil tweaks, preferences and update profile in use.

    A step that fails is reported and the rest still run; within a step, one
    failing item doesn't stop the others. An OK / WARN / FAIL / SKIP summary is
    printed at the end, and the script exits non-zero if any step failed. WARN
    means the step finished but hit something it could only warn about; it
    doesn't fail the run. A step with nothing configured is skipped. The
    script never reboots or restarts Explorer; it says when a restart is
    needed.

    Idempotent: re-run it now and then to put back anything missing. Each run
    only changes what differs from the configuration. Steps 3, 12, 14, 15 and
    24 run every time but leave the same end state. Supports -WhatIf.

    Irreversible actions ask for confirmation: the UEFI-locked RunAsPPL
    setting, the deny-Everyone ACLs (Razer folder, Store database), the
    folder-view reset and the temporary-files cleanup. Pass -Confirm:$false
    for an unattended run.

    Steps:
       1. Windows optional features - enables each feature in $WindowsFeatures
          (and any parent feature it needs) and disables each one in
          $DisabledWindowsFeatures. Features in neither list are left as they
          are. A feature this Windows edition doesn't offer (Hyper-V and
          Sandbox need Pro or above) fails that feature, not the whole step.
       2. winget packages - installs each id in $WingetPackages by exact id
          from the winget source (--no-upgrade). A package that is already
          installed is never upgraded; that is windows_maintenance.ps1's job.
       3. O&O ShutUp10++ settings - Import: downloads the latest OOSU10.exe
          from $ShutUp10Url into an Administrators/SYSTEM-only folder under
          %ProgramData%, runs it only if O&O Software GmbH's signature is valid
          and the build is at least $ShutUp10MinimumVersion, imports
          $ShutUp10ConfigPath with /quiet and no restore point (/nosrp), then
          deletes it. It runs before the registry and service steps so this
          script's own settings win where both touch the same setting. To
          refresh the config, re-export from O&O ShutUp10++ (File menu) into
          configs\ooshutup10\ooshutup10.cfg.
       4. Registry settings - writes each entry in $RegistrySettings, creating
          the key if needed (a value with the wrong data or type is
          overwritten), then deletes each value in $RemovedRegistryValues.
          HKCU entries apply to the account running the script. Notable
          effects:
          - RunAsPPL (LSA protection) is UEFI-locked once active; undoing it
            needs Microsoft's LSA Protected Process Opt-out tool. It and
            several others need a restart.
          - Windows Script Host (wscript/cscript) is disabled, which breaks
            register_yubikey_attach_task.ps1's VBScript wrapper.
          - Windows Update is pinned to the installed feature version (quality
            updates and drivers still install until that version ends
            service). On a build with neither DisplayVersion nor ReleaseId the
            pin is skipped with a warning.
       5. Service startup types - sets each service in $ServiceStartupTypes
          (sshd and LanmanServer are disabled). Running services are not
          stopped or started; the new type applies from the next boot. A
          service that doesn't exist is warned about and skipped.
       6. Remove app packages - removes each package in $RemovedAppxPackages
          for all users, closing its running processes first. System packages
          Windows marks as non-removable are reported and skipped.
       7. Windows AI CoreAI package - Remove: marks the current user's
          MicrosoftWindows.Client.CoreAI package end-of-life and removes it.
       8. Windows Update tasks - Enable: enables the disabled scheduled tasks
          in $WindowsUpdateTaskPaths. A task Windows won't let an
          administrator change is warned about, not failed.
       9. IPv6 on network adapters - Disable: unbinds IPv6 from every
          adapter. Hyper-V recreates its vEthernet adapters with IPv6
          bound, so a re-run unbinds them again.
      10. Teredo - Disable.
      11. Adobe URL block list - Enable: downloads the list pinned in
          $AdobeBlockListUrl, checks its SHA-256, and writes its
          "0.0.0.0 <domain>" lines into one marked block in the hosts file,
          replacing the block from the previous run. The hosts file is
          replaced atomically and the previous one kept as hosts.bak.
      12. Razer software auto-install - Disable: empties
          %SystemRoot%\Installer\Razer and denies Everyone write access to it.
      13. Right-click menu previous layout - Enable.
      14. Hibernation - Disable: powercfg /hibernate off (deletes hiberfil.sys).
      15. Store recommended search results - Disable: denies Everyone access
          to the Store's store.db. Warned about, not failed, when the Store
          hasn't created that file yet.
      16. Explorer folder type discovery - Disable: deletes the saved folder
          views (Bags, BagMRU) and sets one generic view for every folder.
          Destructive the first time: every folder's saved view is reset.
      17. Defender attack surface reduction rules - Set: adds each rule in
          $AsrRules (block or audit) with Add-MpPreference, which merges into
          the existing list, then reads them back (Tamper Protection can stop
          a change silently).
      18. Defender network and cloud protection - Set: network protection on,
          cloud block level High, cloud extended timeout 50 s; a stricter
          existing value is kept.
      19. Password policy - Set: minimum length 14, lockout threshold 10; a
          stricter existing value is kept. The current values are read with
          secedit (any Windows language); if that fails the step warns and
          changes nothing.
      20. Audit policy - Set: turns on the auditing in $AuditSubcategories
          where it is missing; existing auditing is never reduced.
      21. SMB client hardening - Set: requires signing and encryption and
          blocks NTLM on the SMB client.
      22. Firewall hardening - Set: logs blocked traffic (16 MB) on every
          profile, blocks all inbound on the Public profile, and sets the
          connections matching $PrivateNetworkInterfaces (wildcards allowed;
          the Hyper-V Default Switch and WSL adapters are listed) to Private,
          so the Public inbound block doesn't cut off their traffic.
      23. DNS over HTTPS (Cloudflare) - Set: registers the $DohServers
          (1.1.1.1, 1.0.0.1), sets them as the IPv4 DNS servers of every
          physical adapter not matching $DnsExcludedInterfaces, and turns DoH
          on per adapter, with no fallback to plain UDP. To revert an adapter:
          Set-DnsClientServerAddress -InterfaceAlias <name> -ResetServerAddresses
          (and list it in $DnsExcludedInterfaces so a re-run leaves it alone).
      24. Temporary files - Remove: deletes files and folders last written
          more than 24 hours ago in %TEMP% and %SystemRoot%\Temp on every run
          (folders with rd, which does not follow links), skipping files in
          use and any link. A folder that is a drive root or
          a link is refused.

    Hardening applied:
       - LmCompatibilityLevel=5: NTLMv2 only.
       - NetBT P-node (no NetBIOS broadcast), LLMNR and mDNS off.
       - DNS over HTTPS policy: allowed (2), Cloudflare servers registered.
       - SmartScreen on; AutoRun/AutoPlay off; PowerShell script-block logging.
       - RDP (remote connections) is turned off by the O&O config (M027), not
         by the registry list.

.EXAMPLE
    .\windows_setup.ps1

    Runs every step, asking before each irreversible action.

.EXAMPLE
    .\windows_setup.ps1 -Confirm:$false

    Runs every step unattended, without the confirmation prompts.

.EXAMPLE
    .\windows_setup.ps1 -WhatIf

    Shows what each step would install or change without changing anything.

.NOTES
    Requirements: Windows 10/11 (Pro or above for Hyper-V and Sandbox),
    Windows PowerShell 5.1 only (the Appx module is unreliable under PowerShell 7),
    Administrator, the in-box Windows modules it calls, winget (App Installer)
    for the package step, and internet access for the Adobe block list and
    O&O ShutUp10++. The O&O config is read from configs\ooshutup10 in this
    repo.
#>

#Requires -Version 5.1
#Requires -PSEdition Desktop
#Requires -RunAsAdministrator

[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Windows optional feature names to enable
# (Get-WindowsOptionalFeature -Online | Sort-Object FeatureName lists them).
$WindowsFeatures = @(
    'NetFx3'                                    # .NET Framework 3.5 (includes .NET 2.0 and 3.0)
    'NetFx4-AdvSrvs'                            # .NET Framework 4.8 Advanced Services
    'WCF-Services45'                            # WCF Services
    'WCF-TCP-PortSharing45'                     # TCP Port Sharing
    'Containers'                                # Containers
    'Containers-HNS'                            # Host Network Service (hidden)
    'Containers-SDN'                            # Software Defined Networking (hidden)
    'Containers-Server-For-Application-Guard'   # Container Server
    'Containers-DisposableClientVM'             # Windows Sandbox
    'Microsoft-Hyper-V-All'                     # Hyper-V
    'Microsoft-Hyper-V'                         # Hyper-V Platform
    'Microsoft-Hyper-V-Hypervisor'              # Hyper-V Hypervisor
    'Microsoft-Hyper-V-Services'                # Hyper-V Services
    'Microsoft-Hyper-V-Tools-All'               # Hyper-V Management Tools
    'Microsoft-Hyper-V-Management-Clients'      # Hyper-V GUI Management Tools
    'Microsoft-Hyper-V-Management-PowerShell'   # Hyper-V Module for Windows PowerShell
    'HypervisorPlatform'                        # Windows Hypervisor Platform
    'VirtualMachinePlatform'                    # Virtual Machine Platform
    'Microsoft-Windows-Subsystem-Linux'         # Windows Subsystem for Linux
    'MediaPlayback'                             # Media Features
    'WindowsMediaPlayer'                        # Windows Media Player Legacy (App)
    'Printing-PrintToPDFServices-Features'      # Microsoft Print to PDF
    'MSRDC-Infrastructure'                      # Remote Differential Compression API Support
    'SearchEngine-Client-Package'               # Windows Search
)

$DisabledWindowsFeatures = @(
    'Recall'                                    # Windows AI - Disable And Remove
)

# winget package ids to install (winget search <name> to find one).
$WingetPackages = @(
)

# The tweaks below are ported from WinUtil (github.com/ChrisTitusTech/winutil at
# 70c23c8): the "Essential Tweaks" and "Advanced Tweaks" in use, the "Customize
# Preferences" toggles set to the state in use, and the "Recommended" Windows
# Update profile. They differ from WinUtil in these ways:
# - EnableActivityFeed is 0 (WinUtil's 1 turns the feed on).
# - SharedAccess is Manual (Disabled breaks Hyper-V Default Switch NAT).
# - Defender's sample submission is left alone (WinUtil turns it off).
# - IPv6: DisabledComponents is 0x21 (prefer IPv4, tunnels off), not IPv6
#   Disable's 0xFF, which Microsoft advises against; IPv6 Disable's adapter
#   unbinding is kept.
# - Settings Home Page uses the machine-wide SettingsPageVisibility that
#   Windows AI sets, instead of a second, per-user one.
# - The Adobe block list is pinned and hash-checked, and kept in one marked
#   hosts block instead of being appended on every run.
# - Windows Update installs updates automatically: AUOptions is deleted
#   (WinUtil sets 3, download and notify). Drivers are allowed through Windows
#   Update (the driver-search and ExcludeWUDrivers values are deleted, and the
#   Razer tweak's SearchOrderConfig is 1, not 0). Feature updates aren't
#   deferred 365 days; the current feature version is pinned instead. The
#   localhost WSUS cleanup and the UsoSvc start are left out.
# - Copilot is removed as app packages by exact name (no wildcard, no winget uninstall).
# - CscService (Offline Files) is Disabled, not WinUtil's Manual.
# - Explorer isn't restarted; sign out or restart to see Explorer changes.

# Feature version to pin Windows Update to: the one installed now.
$CurrentVersionKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
# DisplayVersion exists from 20H2; older builds only have ReleaseId.
$TargetReleaseVersionInfo = ''
foreach ($valueName in 'DisplayVersion', 'ReleaseId') {
    $versionValue = Get-ItemProperty -LiteralPath $CurrentVersionKey -Name $valueName -ErrorAction SilentlyContinue
    if ($null -ne $versionValue -and $versionValue.$valueName) {
        $TargetReleaseVersionInfo = [string]$versionValue.$valueName
        break
    }
}
if (-not $TargetReleaseVersionInfo) {
    Write-Warning 'Neither DisplayVersion nor ReleaseId found; the Windows Update release pin is skipped.'
}
$TargetProductVersion = 'Windows 10'
if ([int](Get-ItemPropertyValue -LiteralPath $CurrentVersionKey -Name 'CurrentBuildNumber') -ge 22000) {
    $TargetProductVersion = 'Windows 11'
}

# Registry values to set: @{ Path = 'HKCU:\...'; Name = '...'; Value = ...; Type = 'DWord' }
# Type is a Microsoft.Win32.RegistryValueKind name (String, DWord, QWord, ...).
# HKCU is the hive of the account running the script.
# Optional fields: Restart = $true (needs a Windows restart to take effect),
# Irreversible = $true (asks for confirmation first), ListEntry = $true (Name is
# the preferred slot in a numbered list; an existing slot with the same Value is
# reused, else the next free number is used).
$RegistrySettings = @(
    # --- Essential Tweaks ---

    # Activity History - Disable
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'EnableActivityFeed'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'PublishUserActivities'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'UploadUserActivities'; Value = 0; Type = 'DWord' }

    # ConsumerFeatures - Disable
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableWindowsConsumerFeatures'; Value = 1; Type = 'DWord' }

    # Delivery Optimization - Disable
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'; Name = 'DODownloadMode'; Value = 0; Type = 'DWord' }

    # End Task With Right Click - Enable
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings'; Name = 'TaskbarEndTask'; Value = 1; Type = 'DWord' }

    # Hibernation - Disable (plus powercfg /hibernate off, below)
    @{ Path = 'HKLM:\System\CurrentControlSet\Control\Session Manager\Power'; Name = 'HibernateEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FlyoutMenuSettings'; Name = 'ShowHibernateOption'; Value = 0; Type = 'DWord' }

    # Location Tracking - Disable
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location'; Name = 'Value'; Value = 'Deny'; Type = 'String' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Sensor\Overrides\{BFA794E4-F964-4FDB-90F6-51056BFE4B44}'; Name = 'SensorPermissionState'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SYSTEM\Maps'; Name = 'AutoUpdateEnabled'; Value = 0; Type = 'DWord' }

    # Telemetry - Disable
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'; Name = 'Enabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy'; Name = 'TailoredExperiencesWithDiagnosticDataEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy'; Name = 'HasAccepted'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Input\TIPC'; Name = 'Enabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\InputPersonalization'; Name = 'RestrictImplicitInkCollection'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\InputPersonalization'; Name = 'RestrictImplicitTextCollection'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\InputPersonalization\TrainedDataStore'; Name = 'HarvestContacts'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Personalization\Settings'; Name = 'AcceptedPrivacyPolicy'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection'; Name = 'AllowTelemetry'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_TrackProgs'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Siuf\Rules'; Name = 'NumberOfSIUFInPeriod'; Value = 0; Type = 'DWord' }
    # Machine-wide POWERSHELL_TELEMETRY_OPTOUT=1; new sessions see it after the next sign-in.
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'; Name = 'POWERSHELL_TELEMETRY_OPTOUT'; Value = '1'; Type = 'String' }

    # Windows Platform Binary Table (WPBT) - Disable
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'; Name = 'DisableWpbtExecution'; Value = 1; Type = 'DWord'; Restart = $true }

    # --- Advanced Tweaks ---

    # Background Apps - Disable
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'; Name = 'GlobalUserDisabled'; Value = 1; Type = 'DWord' }

    # File Explorer Home and Gallery - Disable
    @{ Path = 'HKCU:\Software\Classes\CLSID\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}'; Name = 'System.IsPinnedToNameSpaceTree'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Classes\CLSID\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}'; Name = 'System.IsPinnedToNameSpaceTree'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'LaunchTo'; Value = 1; Type = 'DWord' }

    # IPv6 - Set IPv4 as Preferred, tunnels off (0x20 + 0x01; plus adapter unbinding and Teredo off, below)
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters'; Name = 'DisabledComponents'; Value = 0x21; Type = 'DWord'; Restart = $true }

    # Microsoft Edge - Debloat
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate'; Name = 'CreateDesktopShortcutDefault'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'PersonalizationReportingEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallBlocklist'; Name = '1'; Value = 'ofefcgjbeghpigppfmkologfjadafddi'; Type = 'String'; ListEntry = $true }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ShowRecommendationsEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'HideFirstRunExperience'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'UserFeedbackAllowed'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ConfigureDoNotTrack'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'AlternateErrorPagesEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeCollectionsEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeShoppingAssistantEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'MicrosoftEdgeInsiderPromotionEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ShowMicrosoftRewards'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'WebWidgetAllowed'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DiagnosticData'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeAssetDeliveryServiceEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'WalletDonationEnabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DefaultBrowserSettingsCampaignEnabled'; Value = 0; Type = 'DWord' }

    # Razer Software Auto-Install - Disable (plus the Installer\Razer folder, below); SearchOrderConfig 1 is
    # the Windows default, so device install can still find drivers on Windows Update
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching'; Name = 'SearchOrderConfig'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Device Installer'; Name = 'DisableCoInstallers'; Value = 1; Type = 'DWord' }

    # Storage Sense - Disable
    @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy'; Name = '01'; Value = 0; Type = 'DWord' }

    # Windows AI - Disable And Remove (plus Recall, packages, WSAIFabricSvc and CoreAI elsewhere)
    # Also covers Settings Home Page - On: Home stays visible because it isn't hidden here.
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'SettingsPageVisibility'; Value = 'hide:aicomponents'; Type = 'String' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\WindowsNotepad'; Name = 'DisableAIFeatures'; Value = 1; Type = 'DWord' }

    # --- Customize Preferences ---

    # BSoD Verbose Mode - Off
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'; Name = 'DisplayParameters'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'; Name = 'DisableEmoticon'; Value = 0; Type = 'DWord' }

    # Dark Theme for Windows - On
    @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'; Name = 'AppsUseLightTheme'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'; Name = 'SystemUsesLightTheme'; Value = 0; Type = 'DWord' }

    # Enable Long Paths - On
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'; Name = 'LongPathsEnabled'; Value = 1; Type = 'DWord' }

    # File Explorer File Extensions - On
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'HideFileExt'; Value = 0; Type = 'DWord' }

    # File Explorer Hidden Files - On
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Hidden'; Value = 1; Type = 'DWord' }

    # Game Mode - Off
    @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AllowAutoGameMode'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AutoGameModeEnabled'; Value = 0; Type = 'DWord' }

    # Logon Screen Acrylic Blur - Off
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'DisableAcrylicBackgroundOnLogon'; Value = 1; Type = 'DWord' }

    # Logon Verbose Mode - Off
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'VerboseStatus'; Value = 0; Type = 'DWord' }

    # Microsoft Outlook New Version - On
    @{ Path = 'HKCU:\SOFTWARE\Microsoft\Office\16.0\Outlook\Preferences'; Name = 'UseNewOutlook'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Microsoft\Office\16.0\Outlook\Options\General'; Name = 'HideNewOutlookToggle'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Policies\Microsoft\Office\16.0\Outlook\Options\General'; Name = 'DoNewOutlookAutoMigration'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKCU:\Software\Policies\Microsoft\Office\16.0\Outlook\Preferences'; Name = 'NewOutlookMigrationUserSetting'; Value = 0; Type = 'DWord' }

    # Mouse Acceleration - Off
    @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseSpeed'; Value = '0'; Type = 'String' }
    @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseThreshold1'; Value = '0'; Type = 'String' }
    @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseThreshold2'; Value = '0'; Type = 'String' }

    # Num Lock on Startup - On (sign-in screen and this account)
    @{ Path = 'Registry::HKEY_USERS\.DEFAULT\Control Panel\Keyboard'; Name = 'InitialKeyboardIndicators'; Value = '2'; Type = 'String' }
    @{ Path = 'HKCU:\Control Panel\Keyboard'; Name = 'InitialKeyboardIndicators'; Value = '2'; Type = 'String' }

    # S0 Sleep Network Connectivity - Off
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\f15576e8-98b7-4186-b944-eafa664402d9'; Name = 'ACSettingIndex'; Value = 0; Type = 'DWord' }

    # Scrollbars Always Visible - Off
    @{ Path = 'HKCU:\Control Panel\Accessibility'; Name = 'DynamicScrollbars'; Value = 1; Type = 'DWord' }

    # Start Menu Bing Search - Off
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search'; Name = 'BingSearchEnabled'; Value = 0; Type = 'DWord' }

    # Start Menu Recommendations - Off
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Start'; Name = 'HideRecommendedSection'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Education'; Name = 'IsEducationEnvironment'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer'; Name = 'HideRecommendedSection'; Value = 1; Type = 'DWord' }

    # Sticky Keys - Off
    @{ Path = 'HKCU:\Control Panel\Accessibility\StickyKeys'; Name = 'Flags'; Value = '58'; Type = 'String' }

    # Taskbar Centered Icons - On
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'TaskbarAl'; Value = 1; Type = 'DWord' }

    # Taskbar Search Icon - Off
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search'; Name = 'SearchboxTaskbarMode'; Value = 0; Type = 'DWord' }

    # Taskbar Task View Icon - Off
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ShowTaskViewButton'; Value = 0; Type = 'DWord' }

    # Window Snapping - On
    @{ Path = 'HKCU:\Control Panel\Desktop'; Name = 'WindowArrangementActive'; Value = '1'; Type = 'String' }

    # --- Windows Update: Recommended ---

    # Blocks manufacturer apps and icons only, not drivers.
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata'; Name = 'PreventDeviceMetadataFromNetwork'; Value = 1; Type = 'DWord' }
    # Stay on the current feature version until it reaches end of service, then Windows moves it on.
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'TargetReleaseVersion'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'ProductVersion'; Value = $TargetProductVersion; Type = 'String' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'TargetReleaseVersionInfo'; Value = $TargetReleaseVersionInfo; Type = 'String' }
    # Defer quality updates 4 days.
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DeferQualityUpdates'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DeferQualityUpdatesPeriodInDays'; Value = 4; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'AUPowerManagement'; Value = 0; Type = 'DWord' }

    # --- Hardening ---

    # UAC: consent prompt without credentials, on the secure desktop
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'ConsentPromptBehaviorAdmin'; Value = 2; Type = 'DWord' }

    # SmartScreen: on, warn before running
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'EnableSmartScreen'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'ShellSmartScreenLevel'; Value = 'Warn'; Type = 'String' }

    # Name resolution: LLMNR, mDNS and NetBIOS broadcast lookups off (NetBIOS P-node = point-to-point only)
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient'; Name = 'EnableMulticast'; Value = 0; Type = 'DWord'; Restart = $true }
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters'; Name = 'NodeType'; Value = 2; Type = 'DWord'; Restart = $true }
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'; Name = 'EnableMDNS'; Value = 0; Type = 'DWord'; Restart = $true }

    # DNS over HTTPS: allowed (2); 3 = require would break a VPN's own DNS server
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient'; Name = 'DoHPolicy'; Value = 2; Type = 'DWord' }

    # LSA: NTLMv2 only, protected process (UEFI-locked: undoing it needs Microsoft's LSA Protected
    # Process Opt-out tool), legacy audit policy overridden by the subcategory settings
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'; Name = 'LmCompatibilityLevel'; Value = 5; Type = 'DWord' }
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'; Name = 'RunAsPPL'; Value = 1; Type = 'DWord'; Restart = $true; Irreversible = $true }
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'; Name = 'SCENoApplyLegacyAuditPolicy'; Value = 1; Type = 'DWord'; Restart = $true }

    # Auditing: command line in process creation events, Security log 192 MB (value in KB)
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit'; Name = 'ProcessCreationIncludeCmdLine_Enabled'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\EventLog\Security'; Name = 'MaxSize'; Value = 196608; Type = 'DWord' }

    # PowerShell script block logging (Windows PowerShell and PowerShell 7)
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging'; Name = 'EnableScriptBlockLogging'; Value = 1; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\PowerShellCore\ScriptBlockLogging'; Name = 'EnableScriptBlockLogging'; Value = 1; Type = 'DWord' }

    # AutoRun / AutoPlay off on every drive type
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'NoDriveTypeAutoRun'; Value = 255; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'NoAutorun'; Value = 1; Type = 'DWord' }

    # Remote Assistance off
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance'; Name = 'fAllowToGetHelp'; Value = 0; Type = 'DWord' }

    # Print spooler: no remote RPC (local printing, e.g. Print to PDF, still works)
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers'; Name = 'RegisterSpoolerRemoteRpcEndPoint'; Value = 2; Type = 'DWord'; Restart = $true }

    # SMB server signing required (for if the Server service is re-enabled)
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters'; Name = 'RequireSecuritySignature'; Value = 1; Type = 'DWord' }

    # Windows Script Host off (64-bit and 32-bit wscript/cscript)
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows Script Host\Settings'; Name = 'Enabled'; Value = 0; Type = 'DWord' }
    @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Script Host\Settings'; Name = 'Enabled'; Value = 0; Type = 'DWord' }
)

if (-not $TargetReleaseVersionInfo) {
    $releasePinNames = 'TargetReleaseVersion', 'ProductVersion', 'TargetReleaseVersionInfo'
    $RegistrySettings = @($RegistrySettings | Where-Object {
        $_.Path -ne 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -or $_.Name -notin $releasePinNames
    })
}

# Registry values to delete: @{ Path = '...'; Name = '...' }
$RemovedRegistryValues = @(
    # Telemetry - Disable
    @{ Path = 'HKCU:\Software\Microsoft\Siuf\Rules'; Name = 'PeriodInNanoSeconds' }

    # Lock Screen - Disable: Off
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization'; Name = 'NoLockScreen' }

    # Multiplane Overlay - Enabled
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm'; Name = 'OverlayTestMode' }
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'; Name = 'DisableOverlays' }

    # S3 Sleep - Off
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'; Name = 'PlatformAoAcOverride' }

    # Settings Home Page - On (see the WinUtil deviations above)
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'SettingsPageVisibility' }

    # System Tray Battery Percentage - Off
    @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'IsBatteryPercentageEnabled' }

    # Windows Update: Recommended - undo anything that blocks or delays updates
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoUpdate' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config'; Name = 'DODownloadMode' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DisableWindowsUpdateAccess' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'BranchReadinessLevel' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'DeferFeatureUpdatesPeriodInDays' }
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'DeferQualityUpdatesPeriodInDays' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoRebootWithLoggedOnUsers' }
    # Automatic installation and drivers come through Windows Update (see the WinUtil deviations above).
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'AUOptions' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching'; Name = 'DontPromptForWindowsUpdate' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching'; Name = 'DontSearchWindowsUpdate' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching'; Name = 'DriverUpdateWizardWuSearchEnabled' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'ExcludeWUDriversInQualityUpdate' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DeferFeatureUpdates' }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DeferFeatureUpdatesPeriodInDays' }
)

# Service startup types to set: @{ Name = '...'; StartupType = 'Automatic' | 'Manual' | 'Disabled' }
$ServiceStartupTypes = @(
    @{ Name = 'lfsvc'; StartupType = 'Disabled' }           # Location Tracking - Disable
    @{ Name = 'DiagTrack'; StartupType = 'Disabled' }       # Telemetry - Disable
    @{ Name = 'WerSvc'; StartupType = 'Disabled' }          # Telemetry - Disable
    @{ Name = 'CscService'; StartupType = 'Disabled' }      # Services - Disabled (WinUtil: Manual)
    @{ Name = 'MapsBroker'; StartupType = 'Manual' }        # Services - Set to Manual
    @{ Name = 'StorSvc'; StartupType = 'Manual' }           # Services - Set to Manual
    @{ Name = 'SharedAccess'; StartupType = 'Manual' }      # Services - Set to Manual
    @{ Name = 'WSAIFabricSvc'; StartupType = 'Disabled' }   # Windows AI - Disable And Remove
    @{ Name = 'BITS'; StartupType = 'Manual' }              # Windows Update: Recommended
    @{ Name = 'wuauserv'; StartupType = 'Manual' }          # Windows Update: Recommended
    @{ Name = 'UsoSvc'; StartupType = 'Automatic' }         # Windows Update: Recommended
    @{ Name = 'sshd'; StartupType = 'Disabled' }            # Hardening: OpenSSH server (the ssh client is unaffected)
    @{ Name = 'LanmanServer'; StartupType = 'Disabled' }    # Hardening: Server service (no file sharing or admin shares)
)

# Defender attack surface reduction rules: id = action (1 block, 2 audit).
$AsrRules = [ordered]@{
    '56a863a9-875e-4185-98a7-b882c64b5ce5' = 1  # Abuse of exploited vulnerable signed drivers
    '9e6c4e1f-7d60-472f-ba1a-a39ef669e4b2' = 1  # Credential stealing from LSASS
    'e6db77e5-3df2-4cf1-b95a-636979351e5b' = 1  # Persistence through WMI event subscription
    'be9ba2d9-53ea-4cdc-84e5-9b1eeee46550' = 1  # Executable content from email client and webmail
    'd4f940ab-401b-4efc-aadc-ad5f3c50688a' = 1  # Office apps creating child processes
    '3b576869-a4ec-4529-8536-b80a7769e899' = 1  # Office apps creating executable content
    '75668c1f-73b5-4cf0-bb93-3ecf5cb7cc84' = 1  # Office apps injecting into other processes
    '92e97fa1-2edf-4476-bdd6-9dd0b4dddc7b' = 1  # Win32 API calls from Office macros
    '26190899-1602-49e8-8b27-eb1d0a1ce869' = 1  # Office communication app creating child processes
    'd3e037e1-3eb8-44c8-a917-57927947596d' = 1  # JavaScript/VBScript launching downloaded executable content
    '5beb7efe-fd9a-4556-801d-275e5ffc04cc' = 1  # Potentially obfuscated scripts
    'b2b3f03d-6a65-4f7b-a9c7-1c7ef74a9ba4' = 1  # Untrusted and unsigned processes from USB
    '7674ba52-37eb-4a4f-a9a1-f0f9a1619a2c' = 1  # Adobe Reader creating child processes
    'c1db55ab-c21a-4637-bb3f-a12568109d35' = 1  # Advanced protection against ransomware
    '01443614-cd74-433a-b99e-2ecdc07bfc25' = 2  # Executables unless they meet prevalence, age or trusted list
    'd1e49aac-8f56-4280-b9ba-993a6d77406c' = 2  # Process creations from PSExec and WMI
    '33ddedf1-c6e0-47cb-833e-de6133960387' = 2  # Rebooting the machine in Safe Mode
    'c0033c00-d16d-4114-a5a0-dc9b3a7d2ceb' = 2  # Use of copied or impersonated system tools
}

$AuditSubcategories = @(
    @{ Name = 'Process Creation'; Guid = '{0CCE922B-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $false }
    @{ Name = 'Logon'; Guid = '{0CCE9215-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $true }
    @{ Name = 'Special Logon'; Guid = '{0CCE921B-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $false }
    @{ Name = 'Account Lockout'; Guid = '{0CCE9217-69AE-11D9-BED3-505054503030}'; Success = $false; Failure = $true }
    @{ Name = 'User Account Management'; Guid = '{0CCE9235-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $true }
    @{ Name = 'Security Group Management'; Guid = '{0CCE9237-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $false }
    @{ Name = 'Audit Policy Change'; Guid = '{0CCE922F-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $false }
    @{ Name = 'Authentication Policy Change'; Guid = '{0CCE9230-69AE-11D9-BED3-505054503030}'; Success = $true; Failure = $false }
)

# Network connection aliases (wildcards allowed) set to Private, since the Public
# profile blocks all inbound traffic.
$PrivateNetworkInterfaces = @(
    'vEthernet (NixHomelabDev)'
    'vEthernet (Default Switch)'
    'vEthernet (WSL*)'
)

# Physical adapter names (wildcards allowed) that keep their own DNS servers.
$DnsExcludedInterfaces = @()

$DohServers = @(
    @{ Address = '1.1.1.1'; Template = 'https://cloudflare-dns.com/dns-query' }
    @{ Address = '1.0.0.1'; Template = 'https://cloudflare-dns.com/dns-query' }
)

# App package names (wildcards allowed) to remove for all users.
$RemovedAppxPackages = @(
    'Microsoft.WidgetsPlatformRuntime'          # Widgets - Remove
    'MicrosoftWindows.Client.WebExperience'     # Widgets - Remove
    'Microsoft.Copilot'                         # Windows AI - Disable And Remove
    'Microsoft.Windows.Ai.Copilot.Provider'     # Windows AI - Disable And Remove
    'Microsoft.MicrosoftOfficeHub'              # Windows AI - Disable And Remove
)

$WindowsUpdateTaskPaths = @(
    '\Microsoft\Windows\InstallService\*'
    '\Microsoft\Windows\UpdateOrchestrator\*'
    '\Microsoft\Windows\UpdateAssistant\*'
    '\Microsoft\Windows\WaaSMedic\*'
    '\Microsoft\Windows\WindowsUpdate\*'
    '\Microsoft\WindowsUpdate\*'
)

# Adobe URL Block List, pinned to one commit and checked against its SHA-256.
# To update it, change both to a newer commit's file and hash.
$AdobeBlockListUrl = 'https://raw.githubusercontent.com/Ruddernation-Designs/Adobe-URL-Block-List/3512d922db8106b3e704c60fe45f09e353162c20/hosts'
$AdobeBlockListSha256 = '3C64183B4380385AA3C07F1DA743A94DB0642E172A1C49CE80AEBB2A5AC59709'

# O&O ShutUp10++ (always the latest build, so its signing certificate's
# subject and issuer and a minimum version are checked instead of a hash;
# update the three pins if O&O changes the certificate or to reject older
# builds) and the settings file it imports, exported from its File menu.
$ShutUp10Url = 'https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe'
$ShutUp10Signer = 'CN=O&O Software GmbH, O=O&O Software GmbH, L=Berlin, S=Berlin, C=DE'
$ShutUp10Issuer = 'CN=DigiCert Trusted G4 Code Signing RSA4096 SHA384 2021 CA1, O="DigiCert, Inc.", C=US'
$ShutUp10MinimumVersion = [version]'3.7'
$ShutUp10ConfigPath = Join-Path $PSScriptRoot '..\..\configs\ooshutup10\ooshutup10.cfg'

$script:Results = [System.Collections.Generic.List[object]]::new()
$script:RestartNeeded = $false
$script:StepWarnings = [System.Collections.Generic.List[string]]::new()

function Add-StepWarning {
    # Warns and marks the running step WARN in the summary.
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    Write-Warning $Message
    $script:StepWarnings.Add($Message)
}

function Invoke-SetupStep {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [scriptblock]$Action,

        [string]$SkipReason
    )

    Write-Output ''
    Write-Output "==> $Name"

    if ($SkipReason) {
        Write-Output "Skipped: $SkipReason"
        $script:Results.Add([pscustomobject]@{ Step = $Name; Status = 'SKIP'; Detail = $SkipReason })
        return
    }

    $script:StepWarnings.Clear()
    try {
        & $Action
        if ($script:StepWarnings.Count -gt 0) {
            $script:Results.Add([pscustomobject]@{ Step = $Name; Status = 'WARN'; Detail = $script:StepWarnings -join '; ' })
        }
        else {
            $script:Results.Add([pscustomobject]@{ Step = $Name; Status = 'OK'; Detail = '' })
        }
    }
    catch {
        Write-Warning "$Name failed: $($_.Exception.Message)"
        $script:Results.Add([pscustomobject]@{ Step = $Name; Status = 'FAIL'; Detail = $_.Exception.Message })
    }
}

function Enable-OptionalFeature {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    if (-not $PSCmdlet.ShouldProcess($Name, 'Enable Windows optional feature')) {
        return
    }

    $result = Enable-WindowsOptionalFeature -Online -FeatureName $Name -All -NoRestart -ErrorAction Stop
    Write-Output "Enabled: $Name"
    if ($result.RestartNeeded) {
        $script:RestartNeeded = $true
    }
}

function Disable-OptionalFeature {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    if (-not $PSCmdlet.ShouldProcess($Name, 'Disable Windows optional feature')) {
        return
    }

    $result = Disable-WindowsOptionalFeature -Online -FeatureName $Name -NoRestart -ErrorAction Stop
    Write-Output "Disabled: $Name"
    if ($result.RestartNeeded) {
        $script:RestartNeeded = $true
    }
}

function Get-WingetPath {
    # Not the PATH alias in the user-writable %LOCALAPPDATA%\Microsoft\WindowsApps: this script runs elevated.
    $packages = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'WindowsApps'
    $exe = Get-ChildItem -LiteralPath $packages -Directory -Filter 'Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe' -ErrorAction SilentlyContinue |
        Sort-Object -Property { [version]($_.Name -split '_')[1] } -Descending |
        ForEach-Object { Join-Path $_.FullName 'winget.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1
    if (-not $exe) {
        throw 'winget.exe not found under Program Files\WindowsApps. Install App Installer from the Microsoft Store.'
    }
    return $exe
}

function Install-WingetPackage {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [string]$WingetPath
    )

    if (-not $PSCmdlet.ShouldProcess($Id, 'winget install')) {
        return
    }

    $wingetArgs = @(
        'install'
        '--id', $Id
        '--exact'
        '--source', 'winget'
        '--no-upgrade'
        '--accept-source-agreements'
        '--accept-package-agreements'
        '--disable-interactivity'
    )
    & $WingetPath @wingetArgs
    $exitCode = $LASTEXITCODE

    # 0x8A150061: already installed. 0x8A15002B: no applicable upgrade.
    $alreadyInstalled = -1978335135
    $noUpgrade = -1978335189
    if ($exitCode -notin 0, $alreadyInstalled, $noUpgrade) {
        throw "winget install $Id failed (exit code $exitCode)"
    }
}

function Get-ListEntryName {
    # The name of the value in a numbered list key that already holds Value, else the next free number.
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Value
    )

    $key = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($null -eq $key) {
        return '1'
    }
    $highest = 0
    foreach ($name in $key.GetValueNames()) {
        if ("$($key.GetValue($name))" -ceq $Value) {
            return $name
        }
        $number = 0
        if ([int]::TryParse($name, [ref]$number) -and $number -gt $highest) {
            $highest = $number
        }
    }
    [string]($highest + 1)
}

function Set-RegistrySetting {
    # ShouldContinue is deliberate: -Irreversible asks even though ConfirmImpact is not High; -Confirm:$false skips it.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidShouldContinueWithoutForce', '',
        Justification = 'Skipped by -Confirm:$false, which sets $ConfirmPreference to None.')]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [object]$Value,

        [Parameter(Mandatory)]
        [Microsoft.Win32.RegistryValueKind]$Type,

        [switch]$Restart,

        [switch]$Irreversible,

        [switch]$ListEntry
    )

    if ($ListEntry) {
        $Name = Get-ListEntryName -Path $Path -Value $Value
    }

    $key = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    $typeDiffers = $false
    if ($null -ne $key -and $key.GetValueNames() -contains $Name) {
        $typeDiffers = $key.GetValueKind($Name) -ne $Type
        if (-not $typeDiffers -and "$($key.GetValue($Name))" -eq "$Value") {
            Write-Output "Already set: $Path\$Name"
            return
        }
    }

    if (-not $PSCmdlet.ShouldProcess("$Path\$Name", "Set to '$Value' ($Type)")) {
        return
    }
    if ($Irreversible -and $ConfirmPreference -ne 'None' -and
        -not $PSCmdlet.ShouldContinue("$Path\$Name is hard or impossible to undo once active. Continue?", 'Irreversible change')) {
        Add-StepWarning "Skipped (declined): $Path\$Name"
        return
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    if ($typeDiffers) {
        Remove-ItemProperty -LiteralPath $Path -Name $Name
    }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
    Write-Output "Set: $Path\$Name = $Value"
    if ($Restart) {
        $script:RestartNeeded = $true
    }
}

function Remove-RegistrySetting {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue)) {
        Write-Output "Already absent: $Path\$Name"
        return
    }

    if ($PSCmdlet.ShouldProcess("$Path\$Name", 'Delete registry value')) {
        Remove-ItemProperty -LiteralPath $Path -Name $Name
        Write-Output "Deleted: $Path\$Name"
    }
}

function Set-ServiceStartupType {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [ValidateSet('Automatic', 'Manual', 'Disabled')]
        [string]$StartupType
    )

    $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        Add-StepWarning "Not present: $Name"
        return
    }
    if ([string]$service.StartType -eq $StartupType) {
        Write-Output "Already ${StartupType}: $Name"
        return
    }

    if ($PSCmdlet.ShouldProcess($Name, "Set startup type to $StartupType")) {
        Set-Service -Name $Name -StartupType $StartupType
        Write-Output "Set: $Name = $StartupType"
    }
}

function Remove-AppxByName {
    # Removes the app packages matching a name for all users, closing their running processes first.
    # (Not named Remove-AppPackage: that is an Appx module alias, which would shadow this function.)
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $packages = @(Get-AppxPackage -Name $Name -AllUsers | Sort-Object -Property PackageFullName -Unique)
    if ($packages.Count -eq 0) {
        Write-Output "Not installed: $Name"
        return
    }

    foreach ($package in $packages) {
        if ($package.NonRemovable) {
            Write-Output "System package, can't be removed: $($package.PackageFullName)"
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($package.PackageFullName, 'Remove app package for all users')) {
            continue
        }

        if ($package.InstallLocation) {
            $installPrefix = $package.InstallLocation.TrimEnd('\') + '\'
            $running = Get-CimInstance -ClassName Win32_Process |
                Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($installPrefix, [StringComparison]::OrdinalIgnoreCase) }
            foreach ($process in $running) {
                # It may have exited since the lookup.
                Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
            }
        }

        Remove-AppxPackage -Package $package.PackageFullName -AllUsers
        Write-Output "Removed: $($package.PackageFullName)"
    }
}

function Remove-CoreAiPackage {
    # Removes the current user's non-removable CoreAI package by first marking it end-of-life, as WinUtil does.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $packages = @(Get-AppxPackage -Name 'MicrosoftWindows.Client.CoreAI')
    if ($packages.Count -eq 0) {
        Write-Output 'Not installed: MicrosoftWindows.Client.CoreAI'
        return
    }

    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    foreach ($package in $packages) {
        if (-not $PSCmdlet.ShouldProcess($package.PackageFullName, 'Mark end-of-life and remove')) {
            continue
        }
        $endOfLife = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\EndOfLife\$sid\$($package.PackageFullName)"
        if (-not (Test-Path -LiteralPath $endOfLife)) {
            New-Item -Path $endOfLife -Force | Out-Null
        }
        Remove-AppxPackage -Package $package.PackageFullName
        Write-Output "Removed: $($package.PackageFullName)"
    }
}

function Enable-WindowsUpdateTask {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $enabled = 0
    foreach ($taskPath in $WindowsUpdateTaskPaths) {
        # A folder that doesn't exist on this build has no tasks to enable.
        $tasks = @(Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue |
            Where-Object -Property State -EQ -Value 'Disabled')
        foreach ($task in $tasks) {
            $taskName = $task.TaskPath + $task.TaskName
            if (-not $PSCmdlet.ShouldProcess($taskName, 'Enable scheduled task')) {
                continue
            }
            try {
                Enable-ScheduledTask -InputObject $task | Out-Null
                Write-Output "Enabled: $taskName"
                $enabled++
            }
            catch {
                Add-StepWarning "Could not enable ${taskName}: $($_.Exception.Message)"
            }
        }
    }
    if ($enabled -eq 0) {
        Write-Output 'No disabled tasks were enabled.'
    }
}

function Disable-AdapterIpv6 {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $bound = @(Get-NetAdapterBinding -Name '*' -ComponentID 'ms_tcpip6' | Where-Object -Property Enabled -EQ -Value $true)
    if ($bound.Count -eq 0) {
        Write-Output 'Already unbound from every adapter.'
        return
    }

    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($binding in $bound) {
        if (-not $PSCmdlet.ShouldProcess($binding.Name, 'Unbind IPv6')) {
            continue
        }
        try {
            # By description: -Name is wildcard-interpreted.
            Disable-NetAdapterBinding -InterfaceDescription $binding.InterfaceDescription -ComponentID 'ms_tcpip6'
            Write-Output "Unbound: $($binding.Name)"
        }
        catch {
            Write-Warning "Unbinding IPv6 from $($binding.Name) failed: $($_.Exception.Message)"
            $failed.Add($binding.Name)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

function Disable-Teredo {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ([string](Get-NetTeredoConfiguration).Type -eq 'Disabled') {
        Write-Output 'Already disabled.'
        return
    }
    if ($PSCmdlet.ShouldProcess('Teredo', 'Disable')) {
        Set-NetTeredoConfiguration -Type Disabled
        Write-Output 'Disabled.'
    }
}

function Set-AdobeHostsBlock {
    # Writes the pinned Adobe block list into one marked block in the hosts file, replacing the previous block.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    # Windows PowerShell 5.1 may not offer TLS 1.2 by default; GitHub requires it.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $response = Invoke-WebRequest -Uri $AdobeBlockListUrl -UseBasicParsing -TimeoutSec 60
    $bytes = $response.RawContentStream.ToArray()
    $hash = (Get-FileHash -InputStream ([System.IO.MemoryStream]::new($bytes)) -Algorithm SHA256).Hash
    if ($hash -ne $AdobeBlockListSha256) {
        throw "Adobe block list SHA-256 is $hash, expected $AdobeBlockListSha256; hosts not changed."
    }

    $listText = [System.Text.Encoding]::ASCII.GetString($bytes)
    $entries = @(foreach ($line in $listText -split '\r?\n') {
        $line = $line.Trim()
        if ($line -eq '' -or $line.StartsWith('#')) {
            continue
        }
        if ($line -notmatch '^0\.0\.0\.0\s+([A-Za-z0-9._-]+)(\s+#.*)?$') {
            throw "Unexpected line in the Adobe block list, hosts not changed: $line"
        }
        "0.0.0.0 $($Matches[1])"
    })

    $begin = '# BEGIN windows_setup.ps1: Adobe URL block list'
    $end = '# END windows_setup.ps1: Adobe URL block list'
    $hostsPath = Join-Path ([Environment]::SystemDirectory) 'drivers\etc\hosts'
    # Latin-1 maps every byte to one character, so non-ASCII bytes outside the block survive.
    # Line endings are normalised to CRLF and a trailing newline is added.
    $latin1 = [System.Text.Encoding]::GetEncoding(28591)
    $currentLines = [System.IO.File]::ReadAllLines($hostsPath, $latin1)

    $keptLines = [System.Collections.Generic.List[string]]::new()
    $inBlock = $false
    foreach ($line in $currentLines) {
        if ($line -eq $begin) {
            $inBlock = $true
        }
        elseif ($inBlock) {
            $inBlock = $line -ne $end
        }
        else {
            $keptLines.Add($line)
        }
    }
    if ($inBlock) {
        throw "$hostsPath has '$begin' without '$end'; fix it by hand. hosts not changed."
    }
    $desiredLines = [string[]](@($keptLines) + $begin + @($entries) + $end)

    if (($currentLines -join "`n") -ceq ($desiredLines -join "`n")) {
        Write-Output "Already in place: $($entries.Count) domains in $hostsPath"
        return
    }
    if (-not $PSCmdlet.ShouldProcess($hostsPath, "Write the Adobe block ($($entries.Count) domains)")) {
        return
    }

    # Written beside hosts, then swapped in, so a failure never leaves a half-written file.
    $tempPath = Join-Path (Split-Path -Parent $hostsPath) "hosts.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [System.IO.File]::WriteAllLines($tempPath, $desiredLines, $latin1)
        [System.IO.File]::Replace($tempPath, $hostsPath, "$hostsPath.bak")
    }
    finally {
        Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
    }
    Write-Output "Wrote $($entries.Count) domains to $hostsPath (previous file: $hostsPath.bak)"
    & ipconfig.exe /flushdns | Out-Null
    if ($LASTEXITCODE -ne 0) {
        # hosts is already written; a stale cache clears on its own or at the next restart.
        Add-StepWarning "ipconfig /flushdns failed (exit code $LASTEXITCODE)"
    }
}

function Block-RazerInstaller {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param()

    $folder = Join-Path ([Environment]::GetFolderPath('Windows')) 'Installer\Razer'
    if (-not $PSCmdlet.ShouldProcess($folder, 'Empty and deny Everyone write access')) {
        return
    }

    if (Test-Path -LiteralPath $folder) {
        Get-ChildItem -LiteralPath $folder -Force | Remove-Item -Recurse -Force
    }
    else {
        New-Item -ItemType Directory -Path $folder | Out-Null
    }
    # Adding the same deny entry again leaves the ACL unchanged.
    & icacls.exe $folder /deny '*S-1-1-0:(W)' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "icacls failed on $folder (exit code $LASTEXITCODE)"
    }
    Write-Output "Emptied and write-protected: $folder"
}

function Enable-ClassicContextMenu {
    # Brings back the previous right-click menu by giving the new menu's COM classes an empty InprocServer32.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    foreach ($clsid in '{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}', '{51668040-5e31-4023-bbe3-149163bd80f1}') {
        $server = "HKCU:\Software\Classes\CLSID\$clsid\InprocServer32"
        $key = Get-Item -LiteralPath $server -ErrorAction SilentlyContinue
        if ($null -ne $key -and $key.GetValueNames() -contains '' -and $key.GetValue('') -eq '') {
            Write-Output "Already set: $server"
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($server, "Set the default value to ''")) {
            continue
        }
        if ($null -eq $key) {
            New-Item -Path $server -Force | Out-Null
        }
        Set-Item -LiteralPath $server -Value ''
        Write-Output "Set: $server"
        $script:RestartNeeded = $true
    }
}

function Disable-Hibernation {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (-not $PSCmdlet.ShouldProcess('hibernation', 'powercfg /hibernate off')) {
        return
    }
    & powercfg.exe /hibernate off
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg /hibernate off failed (exit code $LASTEXITCODE)"
    }
    Write-Output 'Hibernation is off.'
}

function Deny-StoreSearchDatabase {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param()

    $storeDb = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalState\store.db'
    if (-not (Test-Path -LiteralPath $storeDb)) {
        Add-StepWarning "Not found (open the Microsoft Store once, then re-run): $storeDb"
        return
    }

    if (-not $PSCmdlet.ShouldProcess($storeDb, 'Deny Everyone full control')) {
        return
    }
    # Adding the same deny entry again leaves the ACL unchanged.
    & icacls.exe $storeDb /deny '*S-1-1-0:F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "icacls failed on $storeDb (exit code $LASTEXITCODE)"
    }
    Write-Output "Access denied to Everyone: $storeDb"
}

function Disable-FolderTypeDiscovery {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param()

    $shell = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell'
    $bags = Join-Path $shell 'Bags'
    $bagMru = Join-Path $shell 'BagMRU'
    $allFolders = Join-Path $bags 'AllFolders\Shell'

    $current = Get-ItemProperty -LiteralPath $allFolders -Name 'FolderType' -ErrorAction SilentlyContinue
    if ($null -ne $current -and $current.FolderType -eq 'NotSpecified') {
        Write-Output 'Already disabled.'
        return
    }

    if (-not $PSCmdlet.ShouldProcess($shell, 'Reset saved folder views and set FolderType to NotSpecified')) {
        return
    }
    foreach ($key in $bags, $bagMru) {
        if (Test-Path -LiteralPath $key) {
            Remove-Item -LiteralPath $key -Recurse -Force
        }
    }
    New-Item -Path $allFolders -Force | Out-Null
    New-ItemProperty -LiteralPath $allFolders -Name 'FolderType' -Value 'NotSpecified' -PropertyType String -Force | Out-Null
    Write-Output 'Disabled; sign out and back in to apply.'
}

function Get-AsrRuleAction {
    # Returns the Defender ASR rule actions as a hashtable keyed by lower-case rule id.
    $preference = Get-MpPreference
    $ids = @($preference.AttackSurfaceReductionRules_Ids | Where-Object { $_ })
    $actions = @($preference.AttackSurfaceReductionRules_Actions)
    $current = @{}
    for ($i = 0; $i -lt $ids.Count; $i++) {
        $current[([string]$ids[$i]).ToLowerInvariant()] = [int]$actions[$i]
    }
    $current
}

function Set-AsrRule {
    # Adds each rule in $AsrRules whose action differs. Add-MpPreference merges into the list
    # (Set-MpPreference would replace it and drop rules set elsewhere).
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $current = Get-AsrRuleAction
    $changed = [System.Collections.Generic.List[string]]::new()
    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($id in $AsrRules.Keys) {
        $action = [int]$AsrRules[$id]
        if ($current[$id.ToLowerInvariant()] -eq $action) {
            Write-Output "Already set: ASR rule $id = $action"
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($id, "Set ASR rule action to $action")) {
            continue
        }
        try {
            Add-MpPreference -AttackSurfaceReductionRules_Ids $id -AttackSurfaceReductionRules_Actions $action
            Write-Output "Set: ASR rule $id = $action"
            $changed.Add($id)
        }
        catch {
            Write-Warning "ASR rule $id failed: $($_.Exception.Message)"
            $failed.Add($id)
        }
    }

    # Tamper Protection can make the change silently not apply.
    if ($changed.Count -gt 0) {
        $current = Get-AsrRuleAction
        foreach ($id in $changed | Where-Object { $current[$_.ToLowerInvariant()] -ne [int]$AsrRules[$_] }) {
            Write-Warning "ASR rule $id did not apply (Tamper Protection?)"
            $failed.Add($id)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

function Set-DefenderNetworkCloudProtection {
    # Stricter existing values are kept.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    # Get-MpPreference reads back 1 for Enabled and 2 for High.
    $desired = @(
        @{ Name = 'EnableNetworkProtection'; Value = 'Enabled'; Test = { param($v) $v -eq 1 } }
        @{ Name = 'CloudBlockLevel'; Value = 'High'; Test = { param($v) $v -ge 2 } }
        @{ Name = 'CloudExtendedTimeout'; Value = 50; Test = { param($v) $v -ge 50 } }
    )

    $preference = Get-MpPreference
    $changes = @{}
    foreach ($item in $desired) {
        if (& $item.Test ([int]$preference.($item.Name))) {
            Write-Output "Already set: $($item.Name) ($($preference.($item.Name)))"
        }
        else {
            $changes[$item.Name] = $item.Value
        }
    }
    if ($changes.Count -eq 0) {
        return
    }
    if (-not $PSCmdlet.ShouldProcess('Defender', "Set $($changes.Keys -join ', ')")) {
        return
    }

    Set-MpPreference @changes
    $preference = Get-MpPreference
    $mismatched = @($desired | Where-Object { $changes.ContainsKey($_.Name) -and -not (& $_.Test ([int]$preference.($_.Name))) })
    if ($mismatched.Count -gt 0) {
        throw "did not apply (Tamper Protection?): $(($mismatched | ForEach-Object { $_.Name }) -join ', ')"
    }
    foreach ($name in $changes.Keys) {
        Write-Output "Set: $name = $($changes[$name])"
    }
}

function Get-LocalPasswordPolicy {
    # Reads the current policy with secedit, whose INI keys are the same in every Windows language.
    $exportPath = Join-Path $env:TEMP "windows_setup_secpol_$([guid]::NewGuid().ToString('N')).inf"
    try {
        & secedit.exe /export /cfg $exportPath /areas SECURITYPOLICY | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "secedit /export failed (exit code $LASTEXITCODE)"
        }
        $text = Get-Content -LiteralPath $exportPath -Raw -Encoding Unicode
    }
    finally {
        Remove-Item -LiteralPath $exportPath -Force -ErrorAction SilentlyContinue
    }

    $length = [regex]::Match($text, '(?m)^MinimumPasswordLength\s*=\s*(\d+)')
    $threshold = [regex]::Match($text, '(?m)^LockoutBadCount\s*=\s*(\d+)')
    if (-not $length.Success -or -not $threshold.Success) {
        throw 'MinimumPasswordLength or LockoutBadCount missing from the secedit export'
    }
    [pscustomobject]@{
        MinimumLength    = [int]$length.Groups[1].Value
        LockoutThreshold = [int]$threshold.Groups[1].Value
    }
}

function Set-PasswordPolicy {
    # Stricter existing values are kept; if they can't be read, nothing is changed.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $minimumLength = 14
    $lockoutThreshold = 10

    try {
        $current = Get-LocalPasswordPolicy
    }
    catch {
        Add-StepWarning "Could not read the current password policy, left as it is: $($_.Exception.Message)"
        return
    }

    # A lockout threshold of 0 means never lock out, which needs setting.
    $netArgs = [System.Collections.Generic.List[string]]::new()
    if ($current.MinimumLength -lt $minimumLength) {
        $netArgs.Add("/minpwlen:$minimumLength")
    }
    if ($current.LockoutThreshold -lt 1 -or $current.LockoutThreshold -gt $lockoutThreshold) {
        $netArgs.Add("/lockoutthreshold:$lockoutThreshold")
    }
    if ($netArgs.Count -eq 0) {
        Write-Output "Already set: minimum password length >= $minimumLength, lockout threshold 1-$lockoutThreshold"
        return
    }

    if (-not $PSCmdlet.ShouldProcess('local accounts', "net accounts $($netArgs -join ' ')")) {
        return
    }
    & net.exe accounts @netArgs | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "net accounts failed (exit code $LASTEXITCODE)"
    }
    Write-Output "Set: net accounts $($netArgs -join ' ')"
}

function Set-AuditPolicy {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($subcategory in $AuditSubcategories) {
        try {
            $csv = & auditpol.exe /get "/subcategory:$($subcategory.Guid)" /r
            if ($LASTEXITCODE -ne 0) {
                throw "auditpol /get failed (exit code $LASTEXITCODE)"
            }
            $setting = [string](($csv | Where-Object { $_ } | ConvertFrom-Csv).'Inclusion Setting')

            $enable = [System.Collections.Generic.List[string]]::new()
            if ($subcategory.Success -and $setting -notmatch 'Success') {
                $enable.Add('success')
            }
            if ($subcategory.Failure -and $setting -notmatch 'Failure') {
                $enable.Add('failure')
            }
            if ($enable.Count -eq 0) {
                Write-Output "Already set: audit $($subcategory.Name) ($setting)"
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($subcategory.Name, "Enable $($enable -join ' and ') auditing")) {
                continue
            }

            $auditArgs = @("/subcategory:$($subcategory.Guid)") + @($enable | ForEach-Object { "/${_}:enable" })
            & auditpol.exe /set @auditArgs | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "auditpol /set failed (exit code $LASTEXITCODE)"
            }
            Write-Output "Set: audit $($subcategory.Name) += $($enable -join ', ')"
        }
        catch {
            Write-Warning "Audit $($subcategory.Name) failed: $($_.Exception.Message)"
            $failed.Add($subcategory.Name)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

function Set-SmbClientHardening {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $configuration = Get-SmbClientConfiguration
    $changes = @{}
    foreach ($name in 'RequireSecuritySignature', 'BlockNTLM', 'RequireEncryption') {
        if ($configuration.PSObject.Properties.Name -notcontains $name) {
            Add-StepWarning "Not supported on this build: SMB client $name"
        }
        elseif ($configuration.$name -eq $true) {
            Write-Output "Already set: SMB client $name"
        }
        else {
            $changes[$name] = $true
        }
    }
    if ($changes.Count -eq 0) {
        return
    }
    if ($PSCmdlet.ShouldProcess('SMB client', "Set $($changes.Keys -join ', ')")) {
        Set-SmbClientConfiguration @changes -Force
        Write-Output "Set: SMB client $($changes.Keys -join ', ')"
    }
}

function Set-FirewallHardening {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($profileName in 'Domain', 'Private', 'Public') {
        try {
            $firewallProfile = Get-NetFirewallProfile -Name $profileName
            $changes = @{}
            if ([string]$firewallProfile.LogBlocked -ne 'True') {
                $changes['LogBlocked'] = 'True'
            }
            if ($firewallProfile.LogMaxSizeKilobytes -ne 16384) {
                $changes['LogMaxSizeKilobytes'] = 16384
            }
            if ($profileName -eq 'Public' -and [string]$firewallProfile.AllowInboundRules -ne 'False') {
                $changes['AllowInboundRules'] = 'False'
            }
            if ($changes.Count -eq 0) {
                Write-Output "Already set: firewall $profileName"
                continue
            }
            if ($PSCmdlet.ShouldProcess("$profileName firewall profile", "Set $($changes.Keys -join ', ')")) {
                Set-NetFirewallProfile -Name $profileName @changes
                Write-Output "Set: firewall $profileName ($($changes.Keys -join ', '))"
            }
        }
        catch {
            Write-Warning "Firewall profile $profileName failed: $($_.Exception.Message)"
            $failed.Add($profileName)
        }
    }

    # An unidentified network may revert to Public after a reboot; re-running puts it back.
    $connections = @(Get-NetConnectionProfile)
    foreach ($pattern in $PrivateNetworkInterfaces) {
        $matching = @($connections | Where-Object { $_.InterfaceAlias -like $pattern })
        if ($matching.Count -eq 0) {
            Write-Output "Not present: $pattern"
            continue
        }
        foreach ($connection in $matching) {
            $alias = $connection.InterfaceAlias
            try {
                if ([string]$connection.NetworkCategory -eq 'Private') {
                    Write-Output "Already set: $alias is Private"
                    continue
                }
                if ($PSCmdlet.ShouldProcess($alias, 'Set network category to Private')) {
                    Set-NetConnectionProfile -InterfaceIndex $connection.InterfaceIndex -NetworkCategory Private
                    Write-Output "Set: $alias is Private"
                }
            }
            catch {
                Write-Warning "Network category of $alias failed: $($_.Exception.Message)"
                $failed.Add($alias)
            }
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

function Set-DohSetting {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($server in $DohServers) {
        try {
            $existing = Get-DnsClientDohServerAddress -ServerAddress $server.Address -ErrorAction SilentlyContinue
            if ($null -ne $existing -and
                $existing.DohTemplate -eq $server.Template -and
                $existing.AutoUpgrade -eq $true -and
                $existing.AllowFallbackToUdp -eq $false) {
                Write-Output "Already set: DoH server $($server.Address)"
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($server.Address, "Register DoH template $($server.Template)")) {
                continue
            }
            $dohArgs = @{
                ServerAddress      = $server.Address
                DohTemplate        = $server.Template
                AutoUpgrade        = $true
                AllowFallbackToUdp = $false
            }
            if ($null -eq $existing) {
                Add-DnsClientDohServerAddress @dohArgs | Out-Null
            }
            else {
                Set-DnsClientDohServerAddress @dohArgs | Out-Null
            }
            Write-Output "Set: DoH server $($server.Address)"
        }
        catch {
            Write-Warning "DoH server $($server.Address) failed: $($_.Exception.Message)"
            $failed.Add($server.Address)
        }
    }

    # Without every server registered, plaintext DNS to Cloudflare would be the result.
    if ($failed.Count -gt 0) {
        Write-Warning 'Skipping the adapters: DNS servers and DoH are left as they are.'
        throw "failed: $($failed -join ', ')"
    }

    $addresses = @($DohServers | ForEach-Object { $_.Address })
    $adapters = @(Get-NetAdapter -Physical | Where-Object -Property Status -NE -Value 'Not Present')
    foreach ($adapter in $adapters) {
        if (@($DnsExcludedInterfaces | Where-Object { $adapter.Name -like $_ }).Count -gt 0) {
            Write-Output "Excluded: $($adapter.Name)"
            continue
        }
        try {
            # Per-adapter DoH registry layout is community-documented, not an official API.
            # Written before the DNS servers, so a failure leaves the servers unchanged.
            foreach ($address in $addresses) {
                Set-RegistrySetting -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\$($adapter.InterfaceGuid)\DohInterfaceSettings\Doh\$address" -Name 'DohFlags' -Value 1 -Type QWord
            }

            $currentDns = @((Get-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4).ServerAddresses)
            if (($currentDns -join ',') -eq ($addresses -join ',')) {
                Write-Output "Already set: DNS servers on $($adapter.Name)"
            }
            elseif ($PSCmdlet.ShouldProcess($adapter.Name, "Set IPv4 DNS servers to $($addresses -join ', ')")) {
                Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $addresses
                Write-Output "Set: DNS servers on $($adapter.Name)"
            }
        }
        catch {
            Write-Warning "DNS on $($adapter.Name) failed: $($_.Exception.Message)"
            $failed.Add($adapter.Name)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

function Import-ShutUp10Config {
    # Runs the downloaded exe only if its signature is valid.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $configPath = [System.IO.Path]::GetFullPath($ShutUp10ConfigPath)
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw "O&O config not found: $configPath"
    }
    if (-not $PSCmdlet.ShouldProcess($configPath, "Download $ShutUp10Url and import")) {
        return
    }

    # The folder is created already restricted to SYSTEM and Administrators, under
    # %ProgramData% rather than the user's %TEMP%, so nothing unelevated can swap
    # the exe, rename the folder or plant a DLL beside it.
    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            [System.Security.Principal.SecurityIdentifier]::new($sid), 'FullControl',
            'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    $folder = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) "windows_setup_oosu10_$([guid]::NewGuid().ToString('N'))"
    [System.IO.Directory]::CreateDirectory($folder, $acl) | Out-Null

    try {
        $exe = Join-Path $folder 'OOSU10.exe'
        # TLS 1.2 for 5.1; no progress bar, which slows 5.1 downloads badly.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $ShutUp10Url -OutFile $exe -UseBasicParsing -TimeoutSec 300

        $pinHint = 'Update the $ShutUp10Signer, $ShutUp10Issuer and $ShutUp10MinimumVersion pins in the configuration section of this script if O&O changed them.'
        $signature = Get-AuthenticodeSignature -LiteralPath $exe
        $signer = $signature.SignerCertificate
        if ($signature.Status -ne 'Valid' -or $signer.Subject -cne $ShutUp10Signer -or $signer.Issuer -cne $ShutUp10Issuer) {
            throw "OOSU10.exe signature is $($signature.Status) ($($signer.Subject), issued by $($signer.Issuer)); not run. $pinHint"
        }
        $versionInfo = (Get-Item -LiteralPath $exe).VersionInfo
        $version = [version]::new($versionInfo.FileMajorPart, $versionInfo.FileMinorPart)
        if ($version -lt $ShutUp10MinimumVersion) {
            throw "OOSU10.exe is version $version, older than $ShutUp10MinimumVersion; not run. $pinHint"
        }

        # A GUI app: Start-Process -Wait, since & would not wait for it.
        $process = Start-Process -FilePath $exe -ArgumentList "`"$configPath`"", '/quiet', '/nosrp' -WorkingDirectory $folder -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "OOSU10.exe exited with code $($process.ExitCode)"
        }
        Write-Output "Imported $configPath with O&O ShutUp10++ $((Get-Item -LiteralPath $exe).VersionInfo.FileVersion)"
    }
    finally {
        try {
            Remove-Item -LiteralPath $folder -Recurse -Force
        }
        catch {
            Write-Warning "Could not delete $folder; delete it by hand: $($_.Exception.Message)"
        }
    }
}

function Remove-OldTempItem {
    # Deletes a top-level item written before the cutoff; links are never followed or deleted.
    # Returns 1 if the item was left in place, else 0. Clear-TempFolder gates it with ShouldProcess.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only called from Clear-TempFolder, which gates the folder with ShouldProcess.')]
    param(
        [Parameter(Mandatory)]
        [System.IO.FileSystemInfo]$Item,

        [Parameter(Mandatory)]
        [datetime]$Cutoff
    )

    if (($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $Item.LastWriteTime -gt $Cutoff) {
        return 1
    }
    try {
        if ($Item.PSIsContainer) {
            # rd does not follow junctions, unlike a recursive Remove-Item racing a swapped folder.
            $cmd = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
            $rd = Start-Process -FilePath $cmd -ArgumentList "/d /c rd /s /q `"$($Item.FullName)`"" `
                -Wait -PassThru -WindowStyle Hidden
            if ($rd.ExitCode -ne 0) {
                return 1
            }
        }
        else {
            Remove-Item -LiteralPath $Item.FullName -Force
        }
        return 0
    }
    catch {
        # In use, locked or read-only; left for a later run.
        return 1
    }
}

function Clear-TempFolder {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param()

    $cutoff = (Get-Date).AddHours(-24)
    foreach ($folder in $env:TEMP, (Join-Path ([Environment]::GetFolderPath('Windows')) 'Temp')) {
        if (-not $folder) {
            Add-StepWarning 'A temp folder variable is empty; skipped.'
            continue
        }
        $fullPath = [System.IO.Path]::GetFullPath($folder)
        $isRoot = $fullPath.TrimEnd('\') -eq [System.IO.Path]::GetPathRoot($fullPath).TrimEnd('\')
        $isLink = (Get-Item -LiteralPath $fullPath -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint
        if ($isRoot -or $isLink) {
            Add-StepWarning "Refusing to empty ${fullPath}: it is a drive root or a link."
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($fullPath, 'Delete items not written in the last 24 hours')) {
            continue
        }
        $skipped = 0
        foreach ($item in Get-ChildItem -LiteralPath $fullPath -Force) {
            $skipped += Remove-OldTempItem -Item $item -Cutoff $cutoff
        }
        Write-Output "Cleaned: $fullPath ($skipped items recent, in use, read-only or links, left)"
    }
}

$featuresSkip = ''
if ($WindowsFeatures.Count -eq 0 -and $DisabledWindowsFeatures.Count -eq 0) {
    $featuresSkip = 'no features listed'
}
Invoke-SetupStep -Name 'Windows optional features' -SkipReason $featuresSkip -Action {
    $states = @{}
    foreach ($feature in Get-WindowsOptionalFeature -Online -ErrorAction Stop) {
        $states[$feature.FeatureName] = [string]$feature.State
    }

    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $WindowsFeatures) {
        if (-not $states.ContainsKey($name)) {
            Write-Warning "$name is not available on this Windows edition."
            $failed.Add($name)
            continue
        }
        if ($states[$name] -in 'Enabled', 'EnablePending') {
            Write-Output "Already enabled: $name"
            continue
        }
        try {
            Enable-OptionalFeature -Name $name
        }
        catch {
            Write-Warning "Enabling $name failed: $($_.Exception.Message)"
            $failed.Add($name)
        }
    }
    foreach ($name in $DisabledWindowsFeatures) {
        if (-not $states.ContainsKey($name) -or $states[$name] -notin 'Enabled', 'EnablePending') {
            Write-Output "Already disabled: $name"
            continue
        }
        try {
            Disable-OptionalFeature -Name $name
        }
        catch {
            Write-Warning "Disabling $name failed: $($_.Exception.Message)"
            $failed.Add($name)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

$wingetSkip = ''
if ($WingetPackages.Count -eq 0) {
    $wingetSkip = 'no packages listed'
}
Invoke-SetupStep -Name 'winget packages' -SkipReason $wingetSkip -Action {
    $wingetPath = Get-WingetPath
    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($id in $WingetPackages) {
        try {
            Install-WingetPackage -Id $id -WingetPath $wingetPath
        }
        catch {
            Write-Warning $_.Exception.Message
            $failed.Add($id)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed to install: $($failed -join ', ')"
    }
}

Invoke-SetupStep -Name 'O&O ShutUp10++ settings - Import' -Action { Import-ShutUp10Config }

$registrySkip = ''
if ($RegistrySettings.Count -eq 0 -and $RemovedRegistryValues.Count -eq 0) {
    $registrySkip = 'no settings listed'
}
Invoke-SetupStep -Name 'Registry settings' -SkipReason $registrySkip -Action {
    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($setting in $RegistrySettings) {
        try {
            Set-RegistrySetting @setting
        }
        catch {
            Write-Warning "Setting $($setting.Path)\$($setting.Name) failed: $($_.Exception.Message)"
            $failed.Add("$($setting.Path)\$($setting.Name)")
        }
    }
    foreach ($setting in $RemovedRegistryValues) {
        try {
            Remove-RegistrySetting @setting
        }
        catch {
            Write-Warning "Deleting $($setting.Path)\$($setting.Name) failed: $($_.Exception.Message)"
            $failed.Add("$($setting.Path)\$($setting.Name)")
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

$servicesSkip = ''
if ($ServiceStartupTypes.Count -eq 0) {
    $servicesSkip = 'no services listed'
}
Invoke-SetupStep -Name 'Service startup types' -SkipReason $servicesSkip -Action {
    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($service in $ServiceStartupTypes) {
        try {
            Set-ServiceStartupType @service
        }
        catch {
            Write-Warning "Setting $($service.Name) failed: $($_.Exception.Message)"
            $failed.Add($service.Name)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

$appxSkip = ''
if ($RemovedAppxPackages.Count -eq 0) {
    $appxSkip = 'no packages listed'
}
Invoke-SetupStep -Name 'Remove app packages' -SkipReason $appxSkip -Action {
    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $RemovedAppxPackages) {
        try {
            Remove-AppxByName -Name $name
        }
        catch {
            Write-Warning "Removing $name failed: $($_.Exception.Message)"
            $failed.Add($name)
        }
    }
    if ($failed.Count -gt 0) {
        throw "failed: $($failed -join ', ')"
    }
}

Invoke-SetupStep -Name 'Windows AI CoreAI package - Remove' -Action { Remove-CoreAiPackage }
Invoke-SetupStep -Name 'Windows Update tasks - Enable' -Action { Enable-WindowsUpdateTask }
Invoke-SetupStep -Name 'IPv6 on network adapters - Disable' -Action { Disable-AdapterIpv6 }
Invoke-SetupStep -Name 'Teredo - Disable' -Action { Disable-Teredo }
Invoke-SetupStep -Name 'Adobe URL block list - Enable' -Action { Set-AdobeHostsBlock }
Invoke-SetupStep -Name 'Razer software auto-install - Disable' -Action { Block-RazerInstaller }
Invoke-SetupStep -Name 'Right-click menu previous layout - Enable' -Action { Enable-ClassicContextMenu }
Invoke-SetupStep -Name 'Hibernation - Disable' -Action { Disable-Hibernation }
Invoke-SetupStep -Name 'Store recommended search results - Disable' -Action { Deny-StoreSearchDatabase }
Invoke-SetupStep -Name 'Explorer folder type discovery - Disable' -Action { Disable-FolderTypeDiscovery }
Invoke-SetupStep -Name 'Defender attack surface reduction rules - Set' -Action { Set-AsrRule }
Invoke-SetupStep -Name 'Defender network and cloud protection - Set' -Action { Set-DefenderNetworkCloudProtection }
Invoke-SetupStep -Name 'Password policy - Set' -Action { Set-PasswordPolicy }
Invoke-SetupStep -Name 'Audit policy - Set' -Action { Set-AuditPolicy }
Invoke-SetupStep -Name 'SMB client hardening - Set' -Action { Set-SmbClientHardening }
Invoke-SetupStep -Name 'Firewall hardening - Set' -Action { Set-FirewallHardening }
Invoke-SetupStep -Name 'DNS over HTTPS (Cloudflare) - Set' -Action { Set-DohSetting }
Invoke-SetupStep -Name 'Temporary files - Remove' -Action { Clear-TempFolder }

Write-Output ''
Write-Output 'Summary:'
$script:Results |
    Format-Table -AutoSize -Property Step, Status, Detail |
    Out-String |
    Write-Output

if ($WhatIfPreference) {
    Write-Output 'WhatIf: nothing was changed.'
}

if ($script:RestartNeeded) {
    Write-Warning 'Restart Windows to apply every change.'
}

if ($script:Results | Where-Object -Property Status -EQ -Value 'FAIL') {
    exit 1
}
