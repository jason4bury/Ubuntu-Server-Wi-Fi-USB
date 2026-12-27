<#
.SYNOPSIS
    Ubuntu Server Wi-Fi USB - Makes an Ubuntu Server install USB stick that joins your Wi-Fi by itself.

.DESCRIPTION
    PowerShell/WPF tool for making an Ubuntu Server install USB that joins your Wi-Fi by itself.

    You pick an Ubuntu Server ISO (24.04 or newer, or let the app download the newest LTS), your Wi-Fi
    and a USB stick. The app copies the ISO onto the stick (FAT32, starts on UEFI PCs, Secure Boot
    included) and adds an autoinstall.yaml that the Ubuntu installer reads:
      - early on, it switches Wi-Fi on, installs the Wi-Fi software from the stick and finds the
        laptop's Wi-Fi card, so the installer joins your Wi-Fi by itself;
      - every usual question but the network one is still asked (disk, name, password), so nothing
        is wiped without you; the network is left to the stick, so the installer keeps your Wi-Fi;
      - at the end it makes sure the new server has the Wi-Fi software and your Wi-Fi settings, so it
        comes up on Wi-Fi after the restart (with SSH on, if ticked).
    Wiping and copying the stick needs admin, so that part runs in a second, elevated copy of this
    script (-UsbJob <job file>) and reports back through a status file.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Ubuntu Server Wi-Fi USB v<version>\" release folders, their zips and
                                        "Ubuntu Server Wi-Fi USB.lnk", made by Build.cmd (no exe)
    Settings and log: %APPDATA%\Ubuntu Server Wi-Fi USB

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    # Internal: the elevated copy that wipes and fills the stick is started with the path of a job file.
    [string]$UsbJob
)

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Ubuntu Server Wi-Fi USB v<version>".
$script:AppName     = 'Ubuntu Server Wi-Fi USB'
$script:AppVersion  = '1.07'
$script:Description = 'PowerShell/WPF tool for making an Ubuntu Server install USB that joins your Wi-Fi by itself'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Ubuntu-Server-Wi-Fi-USB'
$script:IsPrivate   = $false
$script:AppId       = 'jason4bury.Ubuntu-Server-Wi-Fi-USB'   # taskbar ID; the shortcut made by New-UbuntuServerWiFiUSBShortcut.ps1 uses the same one
$script:StickLabel  = 'UBUNTU WIFI'   # FAT32 labels are 11 characters at most
$script:MaxFat32    = 32000MB          # Windows only formats FAT32 up to 32 GB, so bigger sticks get a 32 GB partition
$script:MinUbuntu   = [version]'24.04' # the first release whose installer reads autoinstall.yaml from the stick

# ===========================================================================
#  The elevated worker: wipes the stick, copies the ISO onto it, adds the
#  Wi-Fi files. No window; it reports through the status file in the job.
# ===========================================================================
function Invoke-UsbWorker {
    param([Parameter(Mandatory)][string]$JobPath)
    $job = Get-Content -LiteralPath $JobPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $statusPath = $job.StatusPath
    $cancelPath = $job.CancelPath
    $logPath = $job.LogPath
    function Write-WorkLog([string]$Text) {
        try { Add-Content -LiteralPath $logPath -Value ('{0}  [worker] {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Text) -Encoding UTF8 } catch { Write-Verbose 'no log' }
    }
    function Set-WorkStatus([string]$Step, [double]$Percent, [string]$Text, [string]$Problem = '', [switch]$Done, [string]$Letter = '') {
        $o = [ordered]@{ Step = $Step; Percent = [Math]::Round($Percent, 1); Text = $Text; Problem = $Problem; Done = [bool]$Done; Letter = $Letter; Time = (Get-Date).ToString('o') }
        $tmp = "$statusPath.tmp"
        [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $o), (New-Object Text.UTF8Encoding $false))
        Move-Item -LiteralPath $tmp -Destination $statusPath -Force
    }
    function Test-Cancel { if (Test-Path -LiteralPath $cancelPath) { throw [OperationCanceledException]::new('Stopped. The stick is only partly made: make it again before you use it.') } }
    function Get-Letter($Partition) {
        $c = [int][char]$Partition.DriveLetter
        if ($c -gt 0) { return [string][char]$c }
        return ''
    }

    $mountedHere = $false
    $iso = $job.IsoPath
    try {
        Write-WorkLog "Started: disk $($job.DiskNumber), ISO $iso"
        # 1. Open the ISO and check it's an Ubuntu Server new enough to read autoinstall.yaml from the stick.
        Set-WorkStatus 'Iso' 1 'Opening the Ubuntu Server ISO...'
        $img = Get-DiskImage -ImagePath $iso
        if (-not $img.Attached) { $img = Mount-DiskImage -ImagePath $iso -StorageType ISO -PassThru; $mountedHere = $true }
        $src = $null
        for ($i = 0; $i -lt 40 -and -not $src; $i++) {
            $v = Get-Volume -DiskImage $img -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($v -and $v.DriveLetter) { $src = "$($v.DriveLetter):\" } else { Start-Sleep -Milliseconds 250 }
        }
        if (-not $src) { throw "Windows opened the ISO but didn't give it a drive letter, so it can't be read." }
        $infoPath = Join-Path $src '.disk\info'
        if (-not (Test-Path -LiteralPath (Join-Path $src 'casper')) -or -not (Test-Path -LiteralPath $infoPath)) { throw "That ISO isn't an Ubuntu install ISO (it has no casper folder)." }
        $info = (Get-Content -LiteralPath $infoPath -Raw).Trim()
        Write-WorkLog "ISO says: $info"
        if ($info -notmatch 'Server') { throw "That ISO is $info. Use an Ubuntu Server ISO (its name ends live-server-amd64.iso)." }
        if ($info -match '(\d{2}\.\d{2})') { if ([version]$Matches[1] -lt $script:MinUbuntu) { throw "That ISO is $info. Its installer can't read the Wi-Fi settings from the stick: use Ubuntu Server $script:MinUbuntu or newer." } }
        $files = @(Get-ChildItem -LiteralPath $src -Recurse -Force -File -Attributes !ReparsePoint)
        $dirs = @(Get-ChildItem -LiteralPath $src -Recurse -Force -Directory -Attributes !ReparsePoint)
        $big = $files | Where-Object { $_.Length -ge 4GB } | Select-Object -First 1
        if ($big) { throw "$($big.Name) on the ISO is bigger than 4 GB, which a FAT32 stick can't hold." }
        $total = [double](($files | Measure-Object -Property Length -Sum).Sum)
        Test-Cancel

        # 2. Check it's still the same USB stick, then wipe it: one FAT32 partition (32 GB at most).
        $n = [int]$job.DiskNumber
        $disk = Get-Disk -Number $n
        if ($disk.UniqueId -ne $job.DiskId -or $disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem) {
            throw 'The USB stick list has changed since you chose it (a stick was taken out or put in). Nothing was wiped. Choose the stick again.'
        }
        if ($disk.Size -lt ($total + 64MB)) { throw ('The stick is too small: it holds {0:N1} GB and the ISO needs {1:N1} GB.' -f ($disk.Size / 1GB), ($total / 1GB)) }
        Set-WorkStatus 'Wipe' 3 "Wiping $($disk.FriendlyName)..."
        Write-WorkLog "Wiping disk $n ($($disk.FriendlyName), $([Math]::Round($disk.Size / 1GB, 1)) GB, $($disk.PartitionStyle))"
        if ($disk.IsOffline) { Set-Disk -Number $n -IsOffline $false }
        if ($disk.IsReadOnly) { Set-Disk -Number $n -IsReadOnly $false }
        if ($disk.PartitionStyle -ne 'RAW') { Clear-Disk -Number $n -RemoveData -RemoveOEM -Confirm:$false }
        # Removable sticks often stay MBR (not RAW) after Clear-Disk, and Initialize-Disk then
        # fails with "already initialized": only initialise a RAW disk, otherwise switch it to MBR.
        $disk = Get-Disk -Number $n
        Write-WorkLog "After clearing: $($disk.PartitionStyle)"
        if ($disk.PartitionStyle -eq 'RAW') { Initialize-Disk -Number $n -PartitionStyle MBR }
        elseif ($disk.PartitionStyle -ne 'MBR') { Set-Disk -Number $n -PartitionStyle MBR }
        Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue | Remove-Partition -Confirm:$false -ErrorAction SilentlyContinue
        Write-WorkLog "Ready to partition: $((Get-Disk -Number $n).PartitionStyle)"
        $part = if ($disk.Size -gt ($script:MaxFat32 + 16MB)) { New-Partition -DiskNumber $n -Size $script:MaxFat32 -MbrType FAT32 -IsActive }
                else { New-Partition -DiskNumber $n -UseMaximumSize -MbrType FAT32 -IsActive }
        Set-WorkStatus 'Format' 5 'Formatting the stick (FAT32)...'
        $null = Format-Volume -Partition $part -FileSystem FAT32 -NewFileSystemLabel $script:StickLabel -Confirm:$false -Force
        $letter = ''
        for ($i = 0; $i -lt 60 -and -not $letter; $i++) {
            $p = Get-Partition -DiskNumber $n -PartitionNumber $part.PartitionNumber
            $letter = Get-Letter $p
            if (-not $letter) {
                if ($i -eq 4) { Add-PartitionAccessPath -DiskNumber $n -PartitionNumber $part.PartitionNumber -AssignDriveLetter -ErrorAction SilentlyContinue }
                Start-Sleep -Milliseconds 500
            }
        }
        if (-not $letter) { throw "The stick was formatted but Windows didn't give it a drive letter. Take it out, put it back and make it again." }
        $dest = "$($letter):\"
        Write-WorkLog "Formatted as $dest"
        Test-Cancel

        # 3. Copy everything off the ISO, in 4 MB pieces so the progress bar moves on the big files too.
        foreach ($d in $dirs) { [void][IO.Directory]::CreateDirectory((Join-Path $dest $d.FullName.Substring($src.Length))) }
        $buffer = New-Object byte[] (4MB)
        $done = 0.0
        $tick = [Diagnostics.Stopwatch]::StartNew()
        $start = [Diagnostics.Stopwatch]::StartNew()
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($src.Length)
            $to = Join-Path $dest $rel
            $in = [IO.File]::OpenRead($f.FullName)
            try {
                $out = [IO.File]::Create($to)
                try {
                    while (($r = $in.Read($buffer, 0, $buffer.Length)) -gt 0) {
                        $out.Write($buffer, 0, $r)
                        $done += $r
                        if ($tick.ElapsedMilliseconds -ge 500) {
                            $tick.Restart()
                            Test-Cancel
                            $rate = $done / [Math]::Max(1, $start.Elapsed.TotalSeconds)
                            $left = ($total - $done) / [Math]::Max(1, $rate)
                            $when = if ($left -ge 90) { 'about {0} minutes left' -f [Math]::Ceiling($left / 60) } else { 'under 2 minutes left' }
                            Set-WorkStatus 'Copy' (7 + 88 * $done / $total) ('Copying Ubuntu onto the stick: {0:N1} of {1:N1} GB, {2}' -f ($done / 1GB), ($total / 1GB), $when)
                        }
                    }
                } finally { $out.Dispose() }
            } finally { $in.Dispose() }
        }
        Write-WorkLog ('Copied {0} files, {1:N2} GB in {2:N0} s' -f $files.Count, ($total / 1GB), $start.Elapsed.TotalSeconds)

        # 4. Check every file the ISO lists in md5sum.txt made it (Windows can't read some ISOs' long names).
        Set-WorkStatus 'Check' 96 'Checking the copy...'
        $sumFile = Join-Path $src 'md5sum.txt'
        if (Test-Path -LiteralPath $sumFile) {
            $missing = @()
            foreach ($line in [IO.File]::ReadAllLines($sumFile)) {
                if ($line -match '^[0-9a-f]{32}\s+\.?/?(.+)$') {
                    $rel = $Matches[1].Trim() -replace '/', '\'
                    if (-not (Test-Path -LiteralPath (Join-Path $dest $rel))) { $missing += $rel }
                }
            }
            if ($missing.Count) {
                Write-WorkLog "Missing after copy: $($missing -join ', ')"
                throw "$($missing.Count) of the ISO's files couldn't be read by Windows (the first is $($missing[0])), so the stick wouldn't work. Try a fresh download of the ISO."
            }
        }

        # 5. The Wi-Fi files the installer reads.
        Set-WorkStatus 'Wifi' 98 'Adding your Wi-Fi settings...'
        foreach ($prop in $job.Files.PSObject.Properties) {
            $to = Join-Path $dest $prop.Name
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $to))
            [IO.File]::WriteAllText($to, [string]$prop.Value, (New-Object Text.UTF8Encoding $false))
        }
        Write-VolumeCache -DriveLetter $letter -ErrorAction SilentlyContinue
        if ($mountedHere) { Dismount-DiskImage -ImagePath $iso | Out-Null; $mountedHere = $false }
        Write-WorkLog 'Finished'
        Set-WorkStatus 'Done' 100 'The stick is ready.' -Done -Letter $letter
    } catch {
        $msg = $_.Exception.Message
        Write-WorkLog "Problem: $msg $($_.InvocationInfo.PositionMessage)"
        if ($mountedHere) { try { Dismount-DiskImage -ImagePath $iso | Out-Null } catch { Write-WorkLog 'ISO left open' } }
        Set-WorkStatus 'Failed' 0 '' -Problem $msg -Done
    }
}

if ($UsbJob) {
    Invoke-UsbWorker -JobPath $UsbJob
    return
}

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Ubuntu Server Wi-Fi USB v<version>\
#  (or wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""))
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tool: %APPDATA%\<App Name>. USWU_DATA_DIR overrides it (for tests). #>
    if ($env:USWU_DATA_DIR) { return $env:USWU_DATA_DIR }
    return (Join-Path $env:APPDATA $script:AppName)
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. The Wi-Fi password is never saved. #>
    $s = [ordered]@{
        Look           = 'System'   # Light, Dark or System (the same as Windows)
        IsoPath        = ''
        DownloadFolder = ''         # empty: your Downloads folder
        WifiName       = ''
        Hidden         = 'False'
        Language       = 'UK'       # UK, US or Ask
        Ssh            = 'True'
        NoIpv6         = 'False'    # True: the new server runs without IPv6
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Format-Size([double]$Bytes) {
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N0} MB' -f ($Bytes / 1MB) }
    return '{0:N0} KB' -f ($Bytes / 1KB)
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  (USWU_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no theme setting in the registry: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#C7471A'   # Ubuntu orange, picked by Jason 2026-12-19
if ($env:USWU_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:USWU_PREVIEW_ACCENT }
if ($env:USWU_PREVIEW_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:USWU_PREVIEW_LOOK -eq 'Light') { $script:Dark = $false }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16); Button = (Get-Mix $script:AccentColour '#121418' 0.85) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.10); Button = $script:AccentColour }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#868C99'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('UswuDwm' -as [type])) { Add-Type -Namespace '' -Name 'UswuDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][UswuDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Ubuntu-Server-Wi-Fi-USB.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text and password boxes (ClearBox
# has its own clear button), tick boxes, drop-down lists, the progress bar and cards.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Button}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Button}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="34"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center"
                    Margin="0,0,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="PasswordBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="Height" Value="34"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="PasswordBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,10,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Button}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Button}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="34"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
      <Style.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></Style.Triggers>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="8"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" Background="{Line}" CornerRadius="4"/>
          <Border x:Name="PART_Indicator" Background="{Button}" CornerRadius="4" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,0,0,10"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,5"/>
    </Style>
    <Style x:Key="Note" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="FontSize" Value="13"/><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Margin" Value="0,8,0,0"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="20,16"/><Setter Property="Margin" Value="0,0,0,14"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="520" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText; $yes.IsDefault = $false; $no.IsDefault = $true } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0" Foreground="{Soft}" TextWrapping="Wrap" FontSize="12" Text="Ubuntu is a trademark of Canonical Ltd. This tool isn't made or endorsed by Canonical."/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Ubuntu-Server-Wi-Fi-USB.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and log: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Ubuntu Server Wi-Fi USB makes an Ubuntu Server install stick for a PC or laptop that can only get online by Wi-Fi. The stick knows your Wi-Fi, so the installer joins it by itself, and the finished server comes up on Wi-Fi after its first restart, with SSH switched on so you can reach it from this PC.
## What you need
- An Ubuntu Server ISO, version 24.04 or newer (the file name ends live-server-amd64.iso). Download the newest finds the newest long-term (LTS) version on releases.ubuntu.com, downloads it and checks it against Ubuntu's published checksum. Choose ISO... picks an ISO you already have on this PC. If releases.ubuntu.com doesn't answer within 15 seconds, or the download gets nothing for 60 seconds, the app stops waiting and says so; a slow download still finishes.
- A USB stick of 4 GB or more. Everything on it is wiped. A stick bigger than 32 GB gets a 32 GB partition, as Windows can only format FAT32 up to that size; the rest is left empty. Look again (or F5) looks for USB sticks again, after you plug one in.
- The Wi-Fi name and password. Saved on this PC lists the Wi-Fi networks Windows remembers; picking one fills in its name and password for you.

=== Options
## Extras
- SSH switches on the server's remote login, so you can log in from this PC.
- Turn off IPv6 makes the new server IPv4 only: no IPv6 address on the cable or the Wi-Fi, and IPv6 switched off in the system (/etc/sysctl.d/60-disable-ipv6.conf; delete that file and restart to have it back). Leave it unticked unless you have a reason: most home networks are happy with both.
## Language, keyboard and time zone
The installer doesn't ask about the keyboard: the stick sets it from this choice.
- English (UK), UK keyboard, London: British English, a UK keyboard and London time.
- English (US), US keyboard: American English and a US keyboard.
- Language: let me choose (US keyboard): the installer asks for the language, and the keyboard stays US.
Language and SSH are the installer's first answers, so you can still change them on its screens.

=== Making the stick
## Making the stick
Press Make the USB. Windows asks for admin once (wiping a stick needs it), then the app wipes the stick, copies Ubuntu onto it and adds your Wi-Fi settings. It takes a few minutes. Stop leaves the stick only partly made, so make it again before you use it.
- Only change the Wi-Fi on this stick rewrites just the Wi-Fi settings (and the extras) on a stick this app made before: handy if the password was wrong or you've moved house. It doesn't need admin and takes a second.
- When it's done, Eject the stick safely removes it (like Safely Remove Hardware), so you can take it out straight away. If Windows says no, close any windows that are using the stick and press it again.
## Your Wi-Fi password
The password is written on the stick in autoinstall.yaml (that's how the installer reads it), and on the finished server in /etc/netplan, which only the administrator can read. Wipe or remake the stick before you lend it to anyone. The app never saves the password in its own settings.

=== On the laptop
## On the laptop
1. Plug the stick in and switch on, pressing the boot menu key (F9 on HP, F12 on Dell and Lenovo, F8 on Asus), and choose the USB stick (it may say UEFI).
2. Choose Try or Install Ubuntu Server.
3. The installer switches Wi-Fi on and joins your network by itself. Answer its questions as usual: it skips the network screen, as the stick looks after the network. Nothing is wiped until you choose the disk and say Continue. On the disk screen, wait about 20 seconds before pressing Done: the installer may still be checking the disks, and pressing Done too soon can crash it.
4. When it says Reboot Now, take the stick out. The server joins your Wi-Fi on its own every time it starts.
5. From this PC: ssh yourname@servername (the name and user you gave the installer).
The stick starts PCs that use UEFI, which is nearly every PC and laptop from 2012 on, and works with Secure Boot on.
## No Wi-Fi on the installer?
If the installer still shows no Wi-Fi, Ubuntu has no driver for that laptop's Wi-Fi card. Log in after a no-network install and run   lspci -nnk | grep -iA3 network   to see the card's name.

=== More
## Look
Light, Dark or the same as Windows, at the bottom right. The new look is used the next time the app starts.
## Where your settings are kept
On this PC in %APPDATA%\Ubuntu Server Wi-Fi USB: settings.json (the ISO, Wi-Fi name and choices, never the password) and a log. About shows the full path. Nothing is sent anywhere, apart from the ISO download from releases.ubuntu.com.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region WIFI-FILES
# ---------------------------------------------------------------------------
#  The files the stick gets on top of Ubuntu:
#    autoinstall.yaml       read by the Ubuntu installer (24.04+) from the stick's top folder.
#                           interactive-sections lists every usual question except network: the installer's
#                           network screen would swap our Wi-Fi for a cable-only setup and drop the Wi-Fi.
#    usb-wifi\find-wifi.sh  run early: finds the Wi-Fi card's name (netplan's Wi-Fi needs the real name,
#                           not a pattern) and puts it into the installer's copy of autoinstall.yaml.
#    usb-wifi\60-wifi.yaml  the Wi-Fi settings for the finished server (the card's name filled in at the end).
#    usb-wifi\no-ipv6       only when IPv6 is to be turned off: tells finish.sh to switch IPv6 off.
#    usb-wifi\finish.sh     run at the end: makes sure the new server has wpasupplicant (from the stick,
#                           no internet needed) and the Wi-Fi settings, and marks network cable sockets
#                           optional so it doesn't wait 2 minutes for an unplugged cable at every start.
#  Shell scripts and YAML are written with Linux line endings.
# ---------------------------------------------------------------------------
function ConvertTo-YamlText([string]$Text) {
    <# A YAML double-quoted string: backslashes and quotes escaped. #>
    return '"' + $Text.Replace('\', '\\').Replace('"', '\"') + '"'
}

function Get-NetplanWifi {
    <# The network section (netplan), indented by $Indent spaces. WIFI_DEVICE is swapped for the card's real name on the laptop. #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password', Justification = 'The Wi-Fi password has to go onto the stick as plain text for the installer to read it.')]
    param([string]$Name, [string]$Password, [bool]$Hidden, [int]$Indent, [bool]$NoIpv6 = $false)
    $ap = @("        $(ConvertTo-YamlText $Name):")
    if ($Password) { $ap += "          password: $(ConvertTo-YamlText $Password)" }
    if ($Hidden) { $ap += '          hidden: true' }
    if ($ap.Count -eq 1) { $ap[0] = "        $(ConvertTo-YamlText $Name): {}" }
    # IPv6 off: no IPv6 link-local address and no router adverts, on the cable and the Wi-Fi.
    $v6 = if ($NoIpv6) { @('      link-local: [ ipv4 ]', '      accept-ra: false') } else { @() }
    $lines = @(
        'network:'
        '  version: 2'
        '  ethernets:'
        '    any-cable:'
        '      match:'
        '        name: "e*"'
        '      dhcp4: true'
        '      optional: true'
    ) + $v6 + @(
        '  wifis:'
        '    WIFI_DEVICE:'
        '      dhcp4: true'
        '      optional: true'
    ) + $v6 + @(
        '      access-points:'
    ) + $ap
    $pad = ' ' * $Indent
    return (($lines | ForEach-Object { $pad + $_ }) -join "`n")
}

function New-StickFiles {
    <# Path on the stick -> file text, for the Wi-Fi and choices given. #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password', Justification = 'The Wi-Fi password has to go onto the stick as plain text for the installer to read it.')]
    param([Parameter(Mandatory)][string]$WifiName, [string]$Password, [bool]$Hidden, [string]$Language = 'UK', [bool]$Ssh = $true, [bool]$NoIpv6 = $false)
    $made = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    $ai = New-Object Collections.Generic.List[string]
    $ai.Add("# Made by $script:AppName v$script:AppVersion on $made ($script:RepoUrl).")
    $ai.Add('# The Ubuntu installer reads this file from the stick. It joins your Wi-Fi by itself and still asks')
    $ai.Add('# every usual question but the network one (nothing is wiped until you choose the disk).')
    $ai.Add('# It holds your Wi-Fi password.')
    $ai.Add('autoinstall:')
    $ai.Add('  version: 1')
    $ai.Add('  interactive-sections:')
    # Every usual question except network: the installer's network screen re-applies its own
    # cable-only setup and drops the Wi-Fi the stick joined.
    # 'oem' must stay in this list. It has no screen, but if it isn't listed the installer applies it
    # at start-up, where it waits for the disk to be confirmed and then for the install's apt step,
    # which can't start until every step after it has been applied: the install never starts.
    # 'keyboard' and 'apt' are left to the stick: on a real install both stayed 'not configured'
    # after their screens (the mirror screen is skipped), so the install waited for them for ever.
    # The stick sets the keyboard from the Language choice and apt uses Ubuntu's normal mirror.
    foreach ($s in 'locale', 'refresh-installer', 'source', 'proxy', 'storage', 'identity', 'ubuntu-pro', 'ssh', 'snaps', 'drivers', 'codecs', 'oem') { $ai.Add("    - $s") }
    $ai.Add('  early-commands:')
    $ai.Add('    - rfkill unblock all || true')
    $ai.Add('    - DEBIAN_FRONTEND=noninteractive apt-get install -y wpasupplicant >/dev/null 2>&1 || true')
    $ai.Add('    - sh /cdrom/usb-wifi/find-wifi.sh || true')
    switch ($Language) {
        'UK' { $ai.Add('  locale: en_GB.UTF-8'); $ai.Add('  keyboard:'); $ai.Add('    layout: gb'); $ai.Add('  timezone: Europe/London') }
        'US' { $ai.Add('  locale: en_US.UTF-8'); $ai.Add('  keyboard:'); $ai.Add('    layout: us') }
    }
    $ai.Add((Get-NetplanWifi -Name $WifiName -Password $Password -Hidden $Hidden -Indent 2 -NoIpv6 $NoIpv6))
    if ($Ssh) { $ai.Add('  ssh:'); $ai.Add('    install-server: true'); $ai.Add('    allow-pw: true') }
    $ai.Add('  late-commands:')
    $ai.Add('    - sh /cdrom/usb-wifi/finish.sh || true')

    $find = @'
#!/bin/sh
# Ubuntu Server Wi-Fi USB: run by the installer early on (early-commands).
# Finds the Wi-Fi card's name (like wlp2s0) and puts it into the installer's copy of autoinstall.yaml,
# as netplan only sets up Wi-Fi by the card's real name.
w=""
n=0
while [ -z "$w" ] && [ $n -lt 20 ]; do
  for d in /sys/class/net/*; do
    if [ -d "$d/wireless" ] || [ -e "$d/phy80211" ]; then w=$(basename "$d"); break; fi
  done
  [ -n "$w" ] || { n=$((n+1)); sleep 1; }
done
[ -n "$w" ] || w=wlan0
echo "$w" > /run/usb-wifi-device
sed -i "s/WIFI_DEVICE/$w/g" /autoinstall.yaml
exit 0
'@
    $finish = @'
#!/bin/sh
# Ubuntu Server Wi-Fi USB: run by the installer at the very end (late-commands), with the new
# server mounted at /target. Makes sure it has the Wi-Fi software and your Wi-Fi settings.
T=/target
w=$(cat /run/usb-wifi-device 2>/dev/null)
[ -n "$w" ] || w=wlan0
if ! chroot $T dpkg -s wpasupplicant >/dev/null 2>&1; then
  curtin in-target -- env DEBIAN_FRONTEND=noninteractive apt-get install -y wpasupplicant >/dev/null 2>&1
  if ! chroot $T dpkg -s wpasupplicant >/dev/null 2>&1; then
    # No luck from the installer's package list: install the packages straight off the stick.
    mkdir -p $T/tmp/usb-wifi
    for p in wpasupplicant libpcsclite1 libnl-3-200 libnl-genl-3-200 libnl-route-3-200; do
      cp /cdrom/pool/main/*/*/${p}_*.deb $T/tmp/usb-wifi/ 2>/dev/null
    done
    chroot $T sh -c 'dpkg -i /tmp/usb-wifi/*.deb' >/dev/null 2>&1
    rm -rf $T/tmp/usb-wifi
  fi
fi
# The installer writes the Wi-Fi it joined into /etc/netplan. If it didn't, add ours.
if ! grep -qs 'wifis' $T/etc/netplan/*.yaml; then
  sed "s/WIFI_DEVICE/$w/g" /cdrom/usb-wifi/60-wifi.yaml > $T/etc/netplan/60-wifi.yaml
  chmod 600 $T/etc/netplan/60-wifi.yaml
fi
# Network cable sockets (names starting with e) optional, so the server doesn't wait 2 minutes at
# every start for a cable that isn't plugged in. cat > keeps each file's owner and mode (600).
# With IPv6 turned off (usb-wifi/no-ipv6 on the stick) they get no IPv6 link-local address either.
v6=0
[ -f /cdrom/usb-wifi/no-ipv6 ] && v6=1
for f in $T/etc/netplan/*.yaml; do
  [ -f "$f" ] || continue
  awk -v v6=$v6 '
    { match($0, /^ */); n = RLENGTH }
    n == 2 && $0 ~ /^  [^ ]/ { sec = ($0 ~ /^  ethernets:[ ]*$/) }
    n <= 4 && $0 !~ /^[ ]*$/ { inb = 0 }
    inb && $0 ~ /^      optional:/ { next }
    inb && v6 == 1 && $0 ~ /^      link-local:/ { next }
    { print }
    sec && n == 4 && $0 ~ /^    e[^ :]*:[ ]*$/ { print "      optional: true"; if (v6 == 1) print "      link-local: [ ipv4 ]"; inb = 1 }
  ' "$f" > /tmp/usb-wifi-netplan.yaml && cat /tmp/usb-wifi-netplan.yaml > "$f" || true
  rm -f /tmp/usb-wifi-netplan.yaml
done
# IPv6 turned off: switched off in the kernel from the first start.
if [ $v6 = 1 ]; then
  mkdir -p $T/etc/sysctl.d
  printf '%s\n' '# Made by Ubuntu Server Wi-Fi USB: IPv6 turned off.' \
    'net.ipv6.conf.all.disable_ipv6 = 1' \
    'net.ipv6.conf.default.disable_ipv6 = 1' \
    'net.ipv6.conf.lo.disable_ipv6 = 1' > $T/etc/sysctl.d/60-disable-ipv6.conf || true
fi
exit 0
'@
    $netplan = "# Made by $script:AppName v$script:AppVersion. The Wi-Fi settings for the finished server.`n" + (Get-NetplanWifi -Name $WifiName -Password $Password -Hidden $Hidden -Indent 0 -NoIpv6 $NoIpv6)
    $files = [ordered]@{
        'autoinstall.yaml'       = (($ai -join "`n") + "`n")
        'usb-wifi\find-wifi.sh'  = ($find -replace "`r`n", "`n")
        'usb-wifi\finish.sh'     = ($finish -replace "`r`n", "`n")
        'usb-wifi\60-wifi.yaml'  = ($netplan + "`n")
    }
    if ($NoIpv6) { $files['usb-wifi\no-ipv6'] = "IPv6 is turned off on the new server (chosen in $script:AppName).`n" }
    return $files
}
#endregion WIFI-FILES

#region WINDOWS-WIFI
# ---------------------------------------------------------------------------
#  Wi-Fi networks this PC has saved (netsh), and a saved network's password.
#  USWU_FAKE_WIFI="Name=Password;Name2=Password2" stands in for them in tests.
# ---------------------------------------------------------------------------
function Get-SavedWifi {
    if ($env:USWU_FAKE_WIFI) { return @($env:USWU_FAKE_WIFI -split ';' | ForEach-Object { ($_ -split '=', 2)[0] }) }
    try {
        $out = & netsh.exe wlan show profiles 2>$null
        if ($LASTEXITCODE -ne 0) { return @() }
        return @($out | Where-Object { $_ -match '^\s{2,}\S[^:]*\s:\s(.+?)\s*$' } | ForEach-Object { $Matches[1] } | Sort-Object -Unique)
    } catch { Write-AppLog "Couldn't read the saved Wi-Fi networks: $($_.Exception.Message)"; return @() }
}

function Get-WifiPassword([string]$Name) {
    if ($env:USWU_FAKE_WIFI) {
        foreach ($p in $env:USWU_FAKE_WIFI -split ';') { $kv = $p -split '=', 2; if ($kv[0] -eq $Name) { return $kv[1] } }
        return ''
    }
    try {
        $out = & netsh.exe wlan show profile "name=$Name" key=clear 2>$null
        foreach ($l in $out) { if ($l -match '^\s*Key Content\s*:\s(.*)$') { return $Matches[1].TrimEnd() } }
    } catch { Write-AppLog "netsh couldn't read $Name : $($_.Exception.Message)" }
    return ''
}
#endregion WINDOWS-WIFI

#region USB-STICKS
# ---------------------------------------------------------------------------
#  USB sticks: only disks on the USB bus that Windows doesn't start from.
#  USWU_FAKE_DISKS=1 shows two made-up sticks (for previews and tests).
# ---------------------------------------------------------------------------
function Get-UsbStick {
    if ($env:USWU_FAKE_DISKS) {
        return @(
            [pscustomobject]@{ Number = 7; UniqueId = 'FAKE1'; Name = 'SanDisk Ultra Fit'; Size = 28.7GB; Letters = @('F:'); MadeBefore = 'F:' }
            [pscustomobject]@{ Number = 8; UniqueId = 'FAKE2'; Name = 'Kingston DataTraveler'; Size = 16GB; Letters = @('G:'); MadeBefore = '' }
        )
    }
    $list = foreach ($d in @(Get-Disk -ErrorAction SilentlyContinue | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Size -gt 0 })) {
        $letters = @(Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { [int][char]$_.DriveLetter -gt 0 } | ForEach-Object { "$($_.DriveLetter):" })
        $made = ''
        foreach ($l in $letters) { if ((Test-Path -LiteralPath "$l\autoinstall.yaml") -and (Test-Path -LiteralPath "$l\usb-wifi\finish.sh")) { $made = $l; break } }
        [pscustomobject]@{ Number = $d.Number; UniqueId = $d.UniqueId; Name = $d.FriendlyName; Size = [double]$d.Size; Letters = $letters; MadeBefore = $made }
    }
    return @($list)
}
#endregion USB-STICKS

#region DOWNLOAD
# ---------------------------------------------------------------------------
#  Download the newest Ubuntu Server LTS (in the background, so the window stays awake).
# ---------------------------------------------------------------------------
$script:DownloadScript = {
    param($Job, $Folder)
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ua = 'Ubuntu-Server-Wi-Fi-USB'
        # The quick look-ups (the list of versions, the checksums) get 15 seconds to answer. The ISO itself has
        # no overall limit, so a slow line still finishes; it only gives up when nothing arrives for 60 seconds.
        $quick = 15000; $stall = 60000; $isoStarted = $false
        $getText = {
            param([string]$Url)
            $r = [Net.HttpWebRequest]::Create($Url)
            $r.UserAgent = $ua; $r.Timeout = $quick; $r.ReadWriteTimeout = $quick
            $resp = $r.GetResponse()
            try { return (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
        }
        $Job.Text = 'Finding the newest Ubuntu Server LTS...'
        $index = & $getText 'https://releases.ubuntu.com/'
        # LTS releases are April releases (.04) of even years: 24.04, 26.04 ...
        $lts = @([regex]::Matches($index, 'href="(\d{2})\.04/"') | ForEach-Object { [int]$_.Groups[1].Value } | Where-Object { $_ % 2 -eq 0 } | Sort-Object -Unique -Descending)
        if (-not $lts.Count) { throw "releases.ubuntu.com didn't list any LTS versions." }
        $iso = $null; $base = $null
        foreach ($y in $lts) {
            $base = "https://releases.ubuntu.com/$y.04/"
            $page = & $getText $base
            $names = @([regex]::Matches($page, 'ubuntu-(\d{2}\.04(?:\.\d+)?)-live-server-amd64\.iso') | ForEach-Object { $_.Value } | Sort-Object -Unique)
            if ($names.Count) { $iso = $names | Sort-Object { [version](($_ -replace '^ubuntu-|-live-server-amd64\.iso$', '') + '.0') } | Select-Object -Last 1; break }
        }
        if (-not $iso) { throw "releases.ubuntu.com has no Ubuntu Server ISO to download." }
        $sums = & $getText ($base + 'SHA256SUMS')
        $want = ''
        foreach ($l in $sums -split "`n") { if ($l -match ('^([0-9a-f]{64})\s+\*?' + [regex]::Escape($iso) + '\s*$')) { $want = $Matches[1] } }
        if (-not $want) { throw "Ubuntu's checksum list has no entry for $iso." }
        $Job.Name = $iso
        $target = Join-Path $Folder $iso
        if (Test-Path -LiteralPath $target) {
            $Job.Text = "Checking the $iso you already have..."
            if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq $want) { $Job.Result = $target; $Job.Text = 'Already downloaded.'; return }
        }
        $part = "$target.part"
        $req = [Net.HttpWebRequest]::Create($base + $iso)
        $req.UserAgent = $ua
        $req.Timeout = $quick; $req.ReadWriteTimeout = $stall   # ReadWriteTimeout is per read: 60 seconds with no data, not a cap on the whole download
        $resp = $req.GetResponse()
        $isoStarted = $true
        try {
            $total = [double]$resp.ContentLength
            $in = $resp.GetResponseStream(); $out = [IO.File]::Create($part)
            try {
                $buf = New-Object byte[] (1MB); $got = 0.0
                $sw = [Diagnostics.Stopwatch]::StartNew(); $tick = [Diagnostics.Stopwatch]::StartNew()
                while (($r = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    if ($Job.Cancel) { throw [OperationCanceledException]::new('Download stopped.') }
                    $out.Write($buf, 0, $r); $got += $r
                    if ($tick.ElapsedMilliseconds -ge 400) {
                        $tick.Restart()
                        $rate = $got / [Math]::Max(1, $sw.Elapsed.TotalSeconds)
                        $Job.Percent = if ($total -gt 0) { 100 * $got / $total } else { 0 }
                        $Job.Text = 'Downloading {0}: {1:N2} of {2:N2} GB at {3:N1} MB/s' -f $iso, ($got / 1GB), ($total / 1GB), ($rate / 1MB)
                    }
                }
            } finally { $out.Dispose(); $in.Dispose() }
        } finally { $resp.Close() }
        $Job.Text = 'Checking the download against Ubuntu''s checksum...'
        $Job.Percent = 100
        if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $want) { Remove-Item -LiteralPath $part -Force; throw 'The download was damaged on the way (its checksum is wrong) and has been deleted. Try again.' }
        Move-Item -LiteralPath $part -Destination $target -Force
        $Job.Result = $target
    } catch {
        $Job.Problem = $_.Exception.Message
        $ex = $_.Exception
        while ($ex -and -not (($ex -is [Net.WebException] -and $ex.Status -eq [Net.WebExceptionStatus]::Timeout) -or
                              ($ex -is [Net.Sockets.SocketException] -and $ex.SocketErrorCode -eq [Net.Sockets.SocketError]::TimedOut))) { $ex = $ex.InnerException }
        if ($ex -and -not $Job.Cancel) {
            $Job.Detail = "$($_.Exception.GetType().FullName): $($_.Exception.Message)"
            $Job.Problem = if ($isoStarted) { "releases.ubuntu.com stopped sending the ISO: nothing arrived for 60 seconds. Check your connection, then try again." }
                           else { "releases.ubuntu.com didn't answer within 15 seconds. Check your connection, then try again." }
        }
        if ($part -and (Test-Path -LiteralPath $part)) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
    } finally { $Job.Done = $true }
}
#endregion DOWNLOAD

#region WINDOW
# ---------------------------------------------------------------------------
#  The main window: the three things to choose on the left, making the stick on the right.
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1220" Height="960" MinWidth="980" MinHeight="660" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Background="{Page}">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="22,16">
      <DockPanel>
        <Image x:Name="Logo" Width="44" Height="44" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnHelp" Content="Help" MinWidth="70"/>
          <Button x:Name="BtnAbout" Content="About" MinWidth="70" Margin="0"/>
        </StackPanel>
        <StackPanel VerticalAlignment="Center">
          <TextBlock FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap" Text="An Ubuntu Server stick that joins your Wi-Fi"/>
          <TextBlock Foreground="{Soft}" Margin="0,2,0,0" TextWrapping="Wrap" Text="For a laptop or PC with no network cable: the installer and the finished server both join your Wi-Fi by themselves."/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="22,10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Look" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,8,0"/>
          <ComboBox x:Name="CmbLook" Width="190">
            <ComboBoxItem Content="Light"/>
            <ComboBoxItem Content="Dark"/>
            <ComboBoxItem Content="The same as Windows"/>
          </ComboBox>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="22,16,22,16">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="18"/><ColumnDefinition Width="400"/></Grid.ColumnDefinitions>
      <ScrollViewer VerticalScrollBarVisibility="Auto">
        <StackPanel Margin="0,0,6,0">
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="1   UBUNTU SERVER" Style="{StaticResource Section}"/>
              <DockPanel>
                <Button x:Name="BtnDownload" DockPanel.Dock="Right" Content="Download the newest" Margin="8,0,0,0" ToolTip="Downloads the newest Ubuntu Server LTS from releases.ubuntu.com and checks it"/>
                <Button x:Name="BtnBrowse" DockPanel.Dock="Right" Content="Choose ISO..." Margin="8,0,0,0"/>
                <TextBox x:Name="TxtIso" Style="{StaticResource ClearBox}" ToolTip="The Ubuntu Server ISO (24.04 or newer)"/>
              </DockPanel>
              <TextBlock x:Name="TxtIsoInfo" Style="{StaticResource Note}"/>
              <DockPanel x:Name="DownloadRow" Margin="0,10,0,0" Visibility="Collapsed">
                <Button x:Name="BtnStopDownload" DockPanel.Dock="Right" Content="Stop" Margin="10,0,0,0"/>
                <StackPanel VerticalAlignment="Center">
                  <ProgressBar x:Name="DownloadBar"/>
                  <TextBlock x:Name="TxtDownload" Style="{StaticResource Note}" Margin="0,6,0,0"/>
                </StackPanel>
              </DockPanel>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="2   YOUR WI-FI" Style="{StaticResource Section}"/>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel>
                  <TextBlock Text="Network name" Style="{StaticResource Label}" Margin="0,0,0,5"/>
                  <TextBox x:Name="TxtSsid" Style="{StaticResource ClearBox}" MaxLength="32"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <TextBlock Text="Saved on this PC" Style="{StaticResource Label}" Margin="0,0,0,5"/>
                  <ComboBox x:Name="CmbSaved" ToolTip="Wi-Fi networks Windows remembers: pick one to fill in its name and password"/>
                </StackPanel>
              </Grid>
              <TextBlock Text="Password" Style="{StaticResource Label}"/>
              <DockPanel>
                <CheckBox x:Name="ChkShowPw" DockPanel.Dock="Right" Content="Show" Margin="14,0,0,0" VerticalAlignment="Center"/>
                <Grid>
                  <PasswordBox x:Name="PwBox" MaxLength="64"/>
                  <TextBox x:Name="PwText" Style="{StaticResource ClearBox}" MaxLength="64" Visibility="Collapsed"/>
                </Grid>
              </DockPanel>
              <CheckBox x:Name="ChkHidden" Content="It's a hidden network (it doesn't show its name)"/>
              <TextBlock x:Name="TxtWifiNote" Style="{StaticResource Note}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="3   USB STICK" Style="{StaticResource Section}"/>
              <DockPanel>
                <Button x:Name="BtnLookAgain" DockPanel.Dock="Right" Content="Look again" Margin="8,0,0,0" ToolTip="Look for USB sticks again (F5)"/>
                <ComboBox x:Name="CmbUsb"/>
              </DockPanel>
              <TextBlock x:Name="TxtUsbInfo" Style="{StaticResource Note}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="4   EXTRAS" Style="{StaticResource Section}"/>
              <DockPanel>
                <TextBlock Text="Language, keyboard and time zone" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,12,0"/>
                <ComboBox x:Name="CmbLanguage" Width="300" HorizontalAlignment="Left">
                  <ComboBoxItem Content="English (UK), UK keyboard, London"/>
                  <ComboBoxItem Content="English (US), US keyboard"/>
                  <ComboBoxItem Content="Language: let me choose (US keyboard)"/>
                </ComboBox>
              </DockPanel>
              <CheckBox x:Name="ChkSsh" Content="Switch on SSH, so I can log in to the server from this PC"/>
              <CheckBox x:Name="ChkNoIpv6" Content="Turn off IPv6 on the new server (IPv4 only)"/>
              <TextBlock Style="{StaticResource Note}" Text="The keyboard is set by the stick. Language and SSH are the installer's first answers: you can still change them on its screens."/>
            </StackPanel>
          </Border>
        </StackPanel>
      </ScrollViewer>
      <Border Grid.Column="2" Style="{StaticResource Card}" VerticalAlignment="Top">
        <StackPanel>
          <TextBlock Text="MAKE THE STICK" Style="{StaticResource Section}"/>
          <StackPanel x:Name="ReadyList"/>
          <Button x:Name="BtnMake" Style="{StaticResource Accent}" Content="Make the USB" Padding="14,11" FontSize="15" Margin="0,16,0,0"/>
          <Button x:Name="BtnWifiOnly" Content="Only change the Wi-Fi on this stick" Margin="0,8,0,0" Visibility="Collapsed"
                  ToolTip="Rewrites just the Wi-Fi settings on a stick this app made before. No wiping, no admin."/>
          <StackPanel x:Name="WorkPanel" Margin="0,18,0,0" Visibility="Collapsed">
            <ProgressBar x:Name="WorkBar"/>
            <TextBlock x:Name="TxtWork" Style="{StaticResource Note}" Foreground="{Ink}"/>
            <Button x:Name="BtnStopWork" Content="Stop" HorizontalAlignment="Left" Margin="0,10,0,0"/>
          </StackPanel>
          <Border x:Name="DonePanel" Background="{Band}" CornerRadius="8" Padding="16,12" Margin="0,18,0,0" Visibility="Collapsed">
            <StackPanel>
              <TextBlock x:Name="TxtDoneHead" FontWeight="SemiBold" Foreground="{Accent}" TextWrapping="Wrap"/>
              <TextBlock x:Name="TxtDone" TextWrapping="Wrap" LineHeight="21" Margin="0,8,0,0" FontSize="13.5"/>
              <Button x:Name="BtnEject" Content="Eject the stick" HorizontalAlignment="Left" Margin="0,12,0,0"
                      ToolTip="Safely removes the stick, so you can take it out."/>
              <TextBlock x:Name="TxtEject" TextWrapping="Wrap" Margin="0,8,0,0" FontSize="13.5" Visibility="Collapsed"/>
            </StackPanel>
          </Border>
        </StackPanel>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Good') {
    $script:UI.TxtStatus.Text = $Text
    $script:UI.TxtStatus.Foreground = Get-Brush $Tone
    $script:StatusTimer.Stop()
    if ($Text -and $Tone -ne 'Bad') { $script:StatusTimer.Start() }
}

function Get-Password {
    if ($script:UI.ChkShowPw.IsChecked) { return $script:UI.PwText.Text }
    return $script:UI.PwBox.Password
}

function Set-Password([string]$Text) {
    $script:UI.PwBox.Password = $Text
    $script:UI.PwText.Text = $Text
}

function Get-IsoVersion([string]$Path) {
    <# The Ubuntu version in an ISO's file name as written there ('24.04.3' from ubuntu-24.04.3-live-server-amd64.iso), or ''. #>
    if ([IO.Path]::GetFileName($Path) -match 'ubuntu-(\d{2}\.\d{2}(?:\.\d+)?)-live-server') { return $Matches[1] }
    return ''
}

function Test-TooOld([string]$Version) {
    <# True for a version older than the first one whose installer reads autoinstall.yaml from the stick. #>
    return [bool]($Version -and [version]$Version.Substring(0, 5) -lt $script:MinUbuntu)
}

function Show-IsoEnd {
    <# Long paths: show the end of the ISO path (the file name), not the start. #>
    $b = $script:UI.TxtIso
    if ($b.IsKeyboardFocused) { return }
    # A one-shot timer, not Dispatcher.BeginInvoke: PowerShell 5.1 picks the wrong
    # BeginInvoke overload for a script block ("Parameter count mismatch").
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(30)
    $t.Add_Tick({ $this.Stop(); $script:UI.TxtIso.ScrollToHorizontalOffset([double]::MaxValue) })
    $t.Start()
}

function Get-Selected {
    <# Everything chosen so far, and what's still missing. #>
    $ui = $script:UI
    $iso = $ui.TxtIso.Text.Trim().Trim('"')
    $pw = Get-Password
    $stick = if ($ui.CmbUsb.SelectedItem -and $ui.CmbUsb.SelectedItem.Tag) { $ui.CmbUsb.SelectedItem.Tag } else { $null }
    $isoOk = $iso -and $iso -like '*.iso' -and (Test-Path -LiteralPath $iso -PathType Leaf)
    $ver = if ($isoOk) { Get-IsoVersion $iso } else { $null }
    if ($isoOk -and (Test-TooOld $ver)) { $isoOk = $false }
    $ssid = $ui.TxtSsid.Text
    $pwOk = (-not $pw) -or ($pw.Length -ge 8 -and $pw.Length -le 63) -or ($pw -match '^[0-9A-Fa-f]{64}$')
    $isoSize = if ($isoOk) { (Get-Item -LiteralPath $iso).Length } else { 0 }
    $stickOk = $stick -and $stick.Size -ge ($isoSize + 64MB) -and $stick.Size -ge 3GB
    return [pscustomobject]@{
        Iso = $iso; IsoOk = [bool]$isoOk; IsoVersion = $ver; IsoSize = $isoSize
        Ssid = $ssid; Password = $pw; WifiOk = [bool]($ssid.Trim() -and $pwOk); PwOk = $pwOk
        Stick = $stick; StickOk = [bool]$stickOk
        Hidden = [bool]$ui.ChkHidden.IsChecked; Ssh = [bool]$ui.ChkSsh.IsChecked; NoIpv6 = [bool]$ui.ChkNoIpv6.IsChecked
        Language = @('UK', 'US', 'Ask')[[Math]::Max(0, $ui.CmbLanguage.SelectedIndex)]
    }
}

function New-ReadyLine([string]$Text, [bool]$Ok) {
    $sp = New-Object Windows.Controls.DockPanel; $sp.Margin = '0,0,0,8'
    $mark = New-Object Windows.Controls.TextBlock
    $mark.FontFamily = 'Segoe MDL2 Assets'; $mark.FontSize = 13; $mark.Width = 24; $mark.VerticalAlignment = 'Top'; $mark.Margin = '0,3,0,0'
    $mark.Text = if ($Ok) { [string][char]0xE73E } else { [string][char]0xE91F }
    $mark.Foreground = if ($Ok) { Get-Brush 'Good' } else { Get-Brush 'Soft' }
    [Windows.Controls.DockPanel]::SetDock($mark, 'Left'); [void]$sp.Children.Add($mark)
    $t = New-Object Windows.Controls.TextBlock; $t.Text = $Text; $t.TextWrapping = 'Wrap'
    if (-not $Ok) { $t.Foreground = Get-Brush 'Soft' }
    [void]$sp.Children.Add($t)
    return $sp
}

function Update-Ready {
    <# The checklist on the right, the notes under each step, and whether Make the USB can be pressed. #>
    $ui = $script:UI
    if (-not $ui) { return }
    $s = Get-Selected
    # Step 1 note
    if (-not $s.Iso) { $ui.TxtIsoInfo.Text = 'Choose an Ubuntu Server ISO you have (24.04 or newer), or download the newest.'; $ui.TxtIsoInfo.Foreground = Get-Brush 'Soft' }
    elseif (-not (Test-Path -LiteralPath $s.Iso -PathType Leaf)) { $ui.TxtIsoInfo.Text = "There's no file there."; $ui.TxtIsoInfo.Foreground = Get-Brush 'Bad' }
    elseif ($s.Iso -notlike '*.iso') { $ui.TxtIsoInfo.Text = "That isn't an .iso file."; $ui.TxtIsoInfo.Foreground = Get-Brush 'Bad' }
    elseif (Test-TooOld $s.IsoVersion) { $ui.TxtIsoInfo.Text = "That's Ubuntu $($s.IsoVersion), whose installer can't read Wi-Fi settings from a stick. Use $script:MinUbuntu or newer."; $ui.TxtIsoInfo.Foreground = Get-Brush 'Bad' }
    elseif (-not $s.IsoVersion) { $ui.TxtIsoInfo.Text = "$(Format-Size $s.IsoSize). The name doesn't look like an Ubuntu Server ISO (…-live-server-amd64.iso); it's checked properly when the stick is made."; $ui.TxtIsoInfo.Foreground = Get-Brush 'Warn' }
    else { $ui.TxtIsoInfo.Text = "Ubuntu Server $($s.IsoVersion), $(Format-Size $s.IsoSize)."; $ui.TxtIsoInfo.Foreground = Get-Brush 'Soft' }
    # Step 2 note
    if ($s.Password -and -not $s.PwOk) { $ui.TxtWifiNote.Text = 'A Wi-Fi password is 8 to 63 characters.'; $ui.TxtWifiNote.Foreground = Get-Brush 'Bad' }
    elseif ($s.Ssid.Trim() -and -not $s.Password) { $ui.TxtWifiNote.Text = 'No password: only right for an open network with no password.'; $ui.TxtWifiNote.Foreground = Get-Brush 'Warn' }
    else { $ui.TxtWifiNote.Text = 'Capital letters matter in both. The password goes on the stick and the server, never in this app''s settings.'; $ui.TxtWifiNote.Foreground = Get-Brush 'Soft' }
    # Step 3 note
    if (-not $ui.CmbUsb.Items.Count -or -not $s.Stick) { $ui.TxtUsbInfo.Text = 'Plug in a USB stick of 4 GB or more, then press Look again.'; $ui.TxtUsbInfo.Foreground = Get-Brush 'Soft' }
    elseif (-not $s.StickOk) { $ui.TxtUsbInfo.Text = "That stick is too small: Ubuntu needs $(Format-Size ([Math]::Max($s.IsoSize + 64MB, 3GB)))."; $ui.TxtUsbInfo.Foreground = Get-Brush 'Bad' }
    else {
        $t = "Everything on $($s.Stick.Name) is wiped."
        if ($s.Stick.Size -gt $script:MaxFat32 + 16MB) { $t += ' It gets a 32 GB partition (the most Windows can format as FAT32); the rest stays empty.' }
        if ($s.Stick.MadeBefore) { $t += ' This app made it before, so you can also just change its Wi-Fi.' }
        $ui.TxtUsbInfo.Text = $t; $ui.TxtUsbInfo.Foreground = Get-Brush 'Warn'
    }
    # The checklist
    $ui.ReadyList.Children.Clear()
    [void]$ui.ReadyList.Children.Add((New-ReadyLine $(if ($s.IsoOk) { "Ubuntu Server $(if ($s.IsoVersion) { $s.IsoVersion })" } else { 'An Ubuntu Server ISO' }) $s.IsoOk))
    [void]$ui.ReadyList.Children.Add((New-ReadyLine $(if ($s.WifiOk) { "Wi-Fi: $($s.Ssid)" } else { 'Your Wi-Fi name and password' }) $s.WifiOk))
    [void]$ui.ReadyList.Children.Add((New-ReadyLine $(if ($s.StickOk) { "$($s.Stick.Name), $(Format-Size $s.Stick.Size)" } else { 'A USB stick' }) $s.StickOk))
    $busy = [bool]($script:Worker -or $script:Download)
    $ui.BtnMake.IsEnabled = $s.IsoOk -and $s.WifiOk -and $s.StickOk -and -not $busy
    $ui.BtnWifiOnly.Visibility = if ($s.Stick -and $s.Stick.MadeBefore) { 'Visible' } else { 'Collapsed' }
    $ui.BtnWifiOnly.IsEnabled = $s.WifiOk -and -not $busy
    foreach ($c in 'BtnBrowse', 'BtnDownload', 'TxtIso', 'CmbUsb', 'BtnLookAgain') { $ui[$c].IsEnabled = -not $busy }
}

function Save-Choices {
    $s = Get-Selected
    $script:Settings.IsoPath = $s.Iso
    $script:Settings.WifiName = $s.Ssid
    $script:Settings.Hidden = [string]$s.Hidden
    $script:Settings.Ssh = [string]$s.Ssh
    $script:Settings.NoIpv6 = [string]$s.NoIpv6
    $script:Settings.Language = $s.Language
    Save-AppSetting
}

function Update-UsbList {
    $ui = $script:UI
    $keep = if ($ui.CmbUsb.SelectedItem -and $ui.CmbUsb.SelectedItem.Tag) { $ui.CmbUsb.SelectedItem.Tag.UniqueId } else { '' }
    $script:Sticks = @(Get-UsbStick)
    $ui.CmbUsb.Items.Clear()
    if (-not $script:Sticks.Count) {
        $it = New-Object Windows.Controls.ComboBoxItem; $it.Content = 'No USB stick found'; $it.IsEnabled = $false
        [void]$ui.CmbUsb.Items.Add($it); $ui.CmbUsb.SelectedIndex = -1
    } else {
        foreach ($d in $script:Sticks) {
            $it = New-Object Windows.Controls.ComboBoxItem
            $where = if ($d.Letters.Count) { "  ($($d.Letters -join ', '))" } else { '' }
            $it.Content = "$($d.Name)  ·  $(Format-Size $d.Size)$where"
            $it.Tag = $d
            [void]$ui.CmbUsb.Items.Add($it)
            if ($d.UniqueId -eq $keep) { $ui.CmbUsb.SelectedItem = $it }
        }
        if ($ui.CmbUsb.SelectedIndex -lt 0 -and $script:Sticks.Count -eq 1) { $ui.CmbUsb.SelectedIndex = 0 }
    }
    Update-Ready
}

function Update-SavedWifi {
    $ui = $script:UI
    $ui.CmbSaved.Items.Clear()
    $names = @(Get-SavedWifi)
    if (-not $names.Count) {
        $it = New-Object Windows.Controls.ComboBoxItem; $it.Content = 'None (this PC has no Wi-Fi)'; $it.IsEnabled = $false
        [void]$ui.CmbSaved.Items.Add($it)
        return
    }
    $ph = New-Object Windows.Controls.ComboBoxItem; $ph.Content = 'Pick one to fill it in'; $ph.IsEnabled = $false; $ph.Foreground = Get-Brush 'Soft'
    [void]$ui.CmbSaved.Items.Add($ph)
    foreach ($n in $names) { [void]$ui.CmbSaved.Items.Add($n) }
    $ui.CmbSaved.SelectedIndex = 0
}

function Invoke-PickSaved {
    $ui = $script:UI
    $name = $ui.CmbSaved.SelectedItem
    if (-not ($name -is [string])) { return }
    $ui.TxtSsid.Text = $name
    $pw = Get-WifiPassword $name
    Set-Password $pw
    Set-Status $(if ($pw) { "Filled in $name and its password from this PC." } else { "Filled in $name. Windows didn't give its password: type it in." }) $(if ($pw) { 'Good' } else { 'Warn' })
    Update-Ready
}

function Invoke-BrowseIso {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Choose the Ubuntu Server ISO'
    $dlg.Filter = 'Ubuntu Server ISO (*.iso)|*.iso|All files (*.*)|*.*'
    $cur = $script:UI.TxtIso.Text.Trim().Trim('"')
    $dlg.InitialDirectory = if ($cur -and (Test-Path -LiteralPath (Split-Path -Parent $cur))) { Split-Path -Parent $cur } else { Get-DownloadFolder }
    if (-not $dlg.ShowDialog($script:Window)) { return }
    $script:UI.TxtIso.Text = $dlg.FileName
    Show-IsoEnd
    Save-Choices
}

function Get-DownloadFolder {
    if ($script:Settings.DownloadFolder -and (Test-Path -LiteralPath $script:Settings.DownloadFolder)) { return $script:Settings.DownloadFolder }
    try {
        $d = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
        if ($d -and (Test-Path -LiteralPath $d)) { return $d }
    } catch { Write-Verbose 'no shell Downloads' }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

function Start-IsoDownload {
    $folder = Get-DownloadFolder
    if (-not (Show-AppMessage "Download the newest Ubuntu Server LTS from releases.ubuntu.com?`n`nIt's about 3 GB and goes into $folder. It's checked against Ubuntu's published checksum when it's finished." -YesText 'Download' -NoText 'Cancel')) { return }
    $job = [hashtable]::Synchronized(@{ Percent = 0.0; Text = 'Starting...'; Done = $false; Problem = ''; Detail = ''; Result = ''; Cancel = $false; Name = '' })
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:DownloadScript).AddArgument($job).AddArgument($folder)
    $script:Download = @{ Job = $job; PS = $ps; Handle = $ps.BeginInvoke() }
    Write-AppLog "Download started into $folder"
    $script:UI.DownloadRow.Visibility = 'Visible'
    $script:UI.DownloadBar.Value = 0
    $script:UI.TxtDownload.Text = 'Starting...'
    Update-Ready
    $script:PollTimer.Start()
}

function Update-Download {
    $d = $script:Download
    if (-not $d) { return }
    $ui = $script:UI
    $ui.DownloadBar.Value = $d.Job.Percent
    $ui.TxtDownload.Text = $d.Job.Text
    if (-not $d.Job.Done) { return }
    try { $d.PS.EndInvoke($d.Handle) } catch { Write-AppLog "Download runspace: $($_.Exception.Message)" }
    $d.PS.Runspace.Dispose(); $d.PS.Dispose()
    $script:Download = $null
    $ui.DownloadRow.Visibility = 'Collapsed'
    if ($d.Job.Problem) {
        Write-AppLog "Download problem: $($d.Job.Problem)"
        if ($d.Job.Detail) { Write-AppLog "Download details: $($d.Job.Detail)" }
        if ($d.Job.Cancel) { Set-Status 'Download stopped.' 'Soft' }
        else { [void](Show-AppMessage "The download didn't work:`n`n$($d.Job.Problem)") }
    } else {
        $ui.TxtIso.Text = $d.Job.Result
        Show-IsoEnd
        Save-Choices
        Write-AppLog "Downloaded $($d.Job.Result)"
        Set-Status "Downloaded and checked $([IO.Path]::GetFileName($d.Job.Result))."
    }
    Update-Ready
}

function Start-MakeUsb {
    $s = Get-Selected
    if (-not ($s.IsoOk -and $s.WifiOk -and $s.StickOk)) { return }
    $q = "Wipe $($s.Stick.Name) ($(Format-Size $s.Stick.Size)) and make it an Ubuntu Server stick for the Wi-Fi network $($s.Ssid)?`n`nEverything on the stick is deleted. Windows asks for admin next."
    if (-not (Show-AppMessage $q -YesText 'Wipe it and make the USB' -NoText 'Cancel')) { return }
    # A fresh look at the stick, in case it was swapped since the list was made.
    $now = @(Get-UsbStick | Where-Object { $_.UniqueId -eq $s.Stick.UniqueId -and $_.Number -eq $s.Stick.Number })
    if (-not $now.Count) { [void](Show-AppMessage "That stick isn't there any more. Press Look again and choose it again."); Update-UsbList; return }
    Save-Choices
    $work = Join-Path $script:DataDir 'Work'
    if (-not (Test-Path -LiteralPath $work)) { New-Item -ItemType Directory -Path $work -Force | Out-Null }
    $jobPath = Join-Path $work 'job.json'; $statusPath = Join-Path $work 'status.json'; $cancelPath = Join-Path $work 'stop'
    foreach ($p in $statusPath, $cancelPath) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
    $job = [ordered]@{
        DiskNumber = $s.Stick.Number; DiskId = $s.Stick.UniqueId; IsoPath = $s.Iso
        StatusPath = $statusPath; CancelPath = $cancelPath; LogPath = $script:LogPath
        Files = (New-StickFiles -WifiName $s.Ssid -Password $s.Password -Hidden $s.Hidden -Language $s.Language -Ssh $s.Ssh -NoIpv6 $s.NoIpv6)
    }
    [IO.File]::WriteAllText($jobPath, (ConvertTo-Json -InputObject $job -Depth 4), (New-Object Text.UTF8Encoding $false))
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"", '-UsbJob', "`"$jobPath`"")
    Write-AppLog "Making a stick: disk $($s.Stick.Number) ($($s.Stick.Name)), ISO $($s.Iso), Wi-Fi $($s.Ssid)"
    try {
        $proc = if ($env:USWU_NO_ELEVATE) { Start-Process -FilePath $ps -ArgumentList $argList -PassThru -WindowStyle Hidden }
                else { Start-Process -FilePath $ps -ArgumentList $argList -Verb RunAs -PassThru -WindowStyle Hidden }
    } catch {
        Remove-Item -LiteralPath $jobPath -Force -ErrorAction SilentlyContinue
        Write-AppLog "Admin refused: $($_.Exception.Message)"
        Set-Status 'Nothing was changed: Windows didn''t give admin, which wiping a stick needs.' 'Warn'
        return
    }
    $script:Worker = @{ Process = $proc; JobPath = $jobPath; StatusPath = $statusPath; CancelPath = $cancelPath; Stick = $s.Stick; Ssid = $s.Ssh; Wifi = $s.Ssid; LastText = '' }
    $ui = $script:UI
    $ui.DonePanel.Visibility = 'Collapsed'
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.Value = 0; $ui.TxtWork.Text = 'Starting...'
    $ui.BtnStopWork.IsEnabled = $true
    Update-Ready
    $script:PollTimer.Start()
}

function Update-Worker {
    $w = $script:Worker
    if (-not $w) { return }
    $ui = $script:UI
    $st = $null
    if (Test-Path -LiteralPath $w.StatusPath) {
        try { $st = [IO.File]::ReadAllText($w.StatusPath) | ConvertFrom-Json } catch { $st = $null }  # timer: the file may be half written, so it's read again next time
    }
    if ($st -and -not $st.Done) { $ui.WorkBar.Value = [double]$st.Percent; $ui.TxtWork.Text = $st.Text; return }
    $ended = try { $w.Process.HasExited } catch { $false <# no process to ask: treat it as still going #> }
    if (-not $st -and -not $ended) { return }
    # Finished (or the worker died without saying why).
    $script:Worker = $null
    Remove-Item -LiteralPath $w.JobPath -Force -ErrorAction SilentlyContinue   # it holds the Wi-Fi password
    Remove-Item -LiteralPath $w.CancelPath -Force -ErrorAction SilentlyContinue
    $ui.WorkPanel.Visibility = 'Collapsed'
    if ($st -and $st.Step -eq 'Done') {
        Show-Done $w.Wifi "$($w.Stick.Name) ($($st.Letter):)" $false $w.Stick
        Set-Status 'The stick is ready.'
    } else {
        $why = if ($st -and $st.Problem) { $st.Problem } else { "It stopped without saying why. The log is in $script:LogPath" }
        [void](Show-AppMessage "The stick wasn't made:`n`n$why")
        Set-Status 'The stick wasn''t made.' 'Bad'
    }
    Update-UsbList
}

function Show-Done([string]$Wifi, [string]$Stick, [bool]$WifiOnly, [object]$Disk) {
    $ui = $script:UI
    $script:DoneDisk = $Disk   # the stick Eject the stick works on, and only that one
    $ui.BtnEject.IsEnabled = [bool]$Disk; $ui.BtnEject.Visibility = if ($Disk) { 'Visible' } else { 'Collapsed' }
    $ui.TxtEject.Visibility = 'Collapsed'
    $ui.TxtDoneHead.Text = if ($WifiOnly) { "$Stick now joins $Wifi." } else { "$Stick is ready for $Wifi." }
    $lines = @(
        '1. Plug it into the laptop, switch on and press the boot menu key (F9 on HP, F12 on Dell and Lenovo). Choose the USB stick.'
        '2. Choose Try or Install Ubuntu Server.'
        "3. The installer joins $Wifi by itself. Answer its questions as usual: nothing is wiped until you choose the disk. On the disk screen, wait about 20 seconds before pressing Done."
        '4. At Reboot Now, take the stick out. The server joins the Wi-Fi every time it starts.'
    )
    if ($ui.ChkSsh.IsChecked) { $lines += '5. From this PC: ssh yourname@servername' }
    $ui.TxtDone.Text = $lines -join "`n"
    $ui.DonePanel.Visibility = 'Visible'
}

function Invoke-UsbEject([object]$Stick) {
    <# Safely removes the USB stick the app just used (the same disk number AND unique ID, on the USB
       bus, never the disk Windows starts from). Flushes its drives, asks Windows to eject it the way
       Safely Remove Hardware does (no admin needed) and checks its drive letters have gone.
       Returns '' when it worked, or the reason it didn't. #>
    if ($env:USWU_FAKE_DISKS) { return '' }   # previews and tests: pretend it worked
    $disk = Get-Disk -Number $Stick.Number -ErrorAction SilentlyContinue
    if (-not $disk -or $disk.UniqueId -ne $Stick.UniqueId) { return 'gone' }
    if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem) { return 'not a USB stick' }
    $letters = @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Where-Object { [int][char]$_.DriveLetter -gt 0 } | ForEach-Object { [string]$_.DriveLetter })
    foreach ($l in $letters) { try { Write-VolumeCache -DriveLetter $l -ErrorAction Stop } catch { Write-AppLog "Flushing ${l}: $($_.Exception.Message)" } }
    if (-not ('UswuEject' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class UswuEject {
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] public static extern int CM_Locate_DevNodeW(out int devInst, string deviceId, int flags);
    [DllImport("cfgmgr32.dll")] public static extern int CM_Get_Parent(out int parent, int devInst, int flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] public static extern int CM_Request_Device_EjectW(int devInst, out int vetoType, StringBuilder vetoName, int nameLength, int flags);
}
'@
    }
    # \\?\usbstor#disk&ven_...#serial#{guid}  ->  USBSTOR\DISK&VEN_...\serial
    $id = (($disk.Path -replace '^\\\\\?\\', '') -replace '#\{[^}]+\}$', '') -replace '#', '\'
    $node = 0
    if ([UswuEject]::CM_Locate_DevNodeW([ref]$node, $id, 0) -ne 0) { return "Windows couldn't find the stick ($id)" }
    # Eject the USB device the disk belongs to (as Safely Remove Hardware does), or else the disk itself.
    $parent = 0; $targets = @()
    if ([UswuEject]::CM_Get_Parent([ref]$parent, $node, 0) -eq 0) { $targets += $parent }
    $targets += $node
    $why = ''
    foreach ($t in $targets) {
        $veto = 0; $name = New-Object Text.StringBuilder 400
        $cr = [UswuEject]::CM_Request_Device_EjectW($t, [ref]$veto, $name, 400, 0)
        if ($cr -eq 0 -and $veto -eq 0) { $why = ''; break }
        $why = "refused (code $cr, veto $veto $name)"
    }
    if ($why) { return $why }
    for ($i = 0; $i -lt 20; $i++) {
        if (-not @($letters | Where-Object { Test-Path -LiteralPath "${_}:\" }).Count) { return '' }
        Start-Sleep -Milliseconds 250
    }
    return 'its drive is still there'
}

function Start-EjectStick {
    $ui = $script:UI
    if (-not $script:DoneDisk) { return }
    $ui.BtnEject.IsEnabled = $false
    $ui.TxtEject.Foreground = Get-Brush 'Soft'; $ui.TxtEject.Text = 'Ejecting the stick...'; $ui.TxtEject.Visibility = 'Visible'
    # A moment for the window to show that, then eject (it can take a few seconds).
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(80)
    $t.Add_Tick({
            $this.Stop()
            Invoke-Safely {
                $ui = $script:UI
                $why = Invoke-UsbEject $script:DoneDisk
                if (-not $why) {
                    Write-AppLog "Ejected disk $($script:DoneDisk.Number) ($($script:DoneDisk.Name))"
                    $ui.TxtEject.Foreground = Get-Brush 'Good'; $ui.TxtEject.Text = 'Safe to remove the stick.'
                    $script:DoneDisk = $null
                    Set-Status 'Safe to remove the stick.' 'Good'
                    Update-UsbList
                } else {
                    Write-AppLog "Eject didn't work: $why"
                    $ui.TxtEject.Foreground = Get-Brush 'Warn'
                    $ui.TxtEject.Text = "Windows couldn't eject it. Close any windows using the stick and try again."
                    $ui.BtnEject.IsEnabled = $true
                }
            }
        })
    $t.Start()
}

function Stop-Work {
    if ($script:Worker) {
        if (-not (Show-AppMessage 'Stop making the stick? It will be only partly made, so make it again before you use it.' -YesText 'Stop' -NoText 'Keep going')) { return }
        [IO.File]::WriteAllText($script:Worker.CancelPath, 'stop')
        $script:UI.BtnStopWork.IsEnabled = $false
        $script:UI.TxtWork.Text = 'Stopping...'
    }
}

function Invoke-WifiOnly {
    $s = Get-Selected
    if (-not ($s.Stick -and $s.Stick.MadeBefore -and $s.WifiOk)) { return }
    $root = "$($s.Stick.MadeBefore)\"
    $files = New-StickFiles -WifiName $s.Ssid -Password $s.Password -Hidden $s.Hidden -Language $s.Language -Ssh $s.Ssh -NoIpv6 $s.NoIpv6
    foreach ($k in $files.Keys) {
        $to = Join-Path $root $k
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $to))
        [IO.File]::WriteAllText($to, $files[$k], (New-Object Text.UTF8Encoding $false))
    }
    # IPv6 back on: take away the flag a stick made with IPv6 off still has.
    $flag = Join-Path $root 'usb-wifi\no-ipv6'
    if (-not $s.NoIpv6 -and (Test-Path -LiteralPath $flag)) { Remove-Item -LiteralPath $flag -Force }
    Save-Choices
    Write-AppLog "Changed the Wi-Fi on $root to $($s.Ssid)"
    Show-Done $s.Ssid "$($s.Stick.Name) ($($s.Stick.MadeBefore))" $true $s.Stick
    Set-Status "The stick's Wi-Fi is now $($s.Ssid)."
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch { Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)") }
}
#endregion WINDOW

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $window.Icon = Get-AssetImage 'Ubuntu-Server-Wi-Fi-USB.ico'
    Set-TitleBar $window
    $ui = @{}
    foreach ($n in 'Logo', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'CmbLook', 'TxtIso', 'BtnBrowse', 'BtnDownload', 'TxtIsoInfo', 'DownloadRow', 'DownloadBar', 'TxtDownload',
        'BtnStopDownload', 'TxtSsid', 'CmbSaved', 'PwBox', 'PwText', 'ChkShowPw', 'ChkHidden', 'TxtWifiNote', 'CmbUsb', 'BtnLookAgain', 'TxtUsbInfo', 'CmbLanguage',
        'ChkSsh', 'ChkNoIpv6', 'ReadyList', 'BtnMake', 'BtnWifiOnly', 'WorkPanel', 'WorkBar', 'TxtWork', 'BtnStopWork', 'DonePanel', 'TxtDoneHead', 'TxtDone', 'BtnEject', 'TxtEject') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $script:Worker = $null; $script:Download = $null
    $script:StatusTimer = New-Object Windows.Threading.DispatcherTimer
    $script:StatusTimer.Interval = [TimeSpan]::FromSeconds(10)
    $script:StatusTimer.Add_Tick({ $script:StatusTimer.Stop(); $script:UI.TxtStatus.Text = '' })
    $script:PollTimer = New-Object Windows.Threading.DispatcherTimer
    $script:PollTimer.Interval = [TimeSpan]::FromMilliseconds(400)
    $script:PollTimer.Add_Tick({
            Invoke-Safely { Update-Download; Update-Worker }
            if (-not $script:Worker -and -not $script:Download) { $script:PollTimer.Stop() }
        })
    $ui.Logo.Source = Get-AssetImage 'Ubuntu-Server-Wi-Fi-USB.png'
    $ui.CmbLook.SelectedIndex = switch ($script:Settings.Look) { 'Light' { 0 } 'Dark' { 1 } default { 2 } }
    $ui.CmbLook.Add_SelectionChanged({
            $script:Settings.Look = @('Light', 'Dark', 'System')[$script:UI.CmbLook.SelectedIndex]; Save-AppSetting
            Set-Status 'The new look is used the next time the app starts.' 'Soft'
        })
    # Saved choices (never the password)
    $ui.TxtIso.Text = $script:Settings.IsoPath
    $ui.TxtSsid.Text = $script:Settings.WifiName
    $ui.ChkHidden.IsChecked = $script:Settings.Hidden -eq 'True'
    $ui.ChkSsh.IsChecked = $script:Settings.Ssh -ne 'False'
    $ui.ChkNoIpv6.IsChecked = $script:Settings.NoIpv6 -eq 'True'
    $ui.CmbLanguage.SelectedIndex = switch ($script:Settings.Language) { 'US' { 1 } 'Ask' { 2 } default { 0 } }

    $ui.BtnBrowse.Add_Click({ Invoke-Safely { Invoke-BrowseIso } })
    $ui.BtnDownload.Add_Click({ Invoke-Safely { Start-IsoDownload } })
    $ui.BtnStopDownload.Add_Click({ if ($script:Download) { $script:Download.Job.Cancel = $true; $script:UI.TxtDownload.Text = 'Stopping...' } })
    $ui.TxtIso.Add_TextChanged({ Update-Ready })
    $ui.TxtIso.Add_LostFocus({ Save-Choices; Show-IsoEnd })
    $ui.TxtSsid.Add_TextChanged({ Update-Ready })
    $ui.TxtSsid.Add_LostFocus({ Save-Choices })
    $ui.CmbSaved.Add_SelectionChanged({ Invoke-Safely { Invoke-PickSaved } })
    $ui.PwBox.Add_PasswordChanged({ if (-not $script:UI.ChkShowPw.IsChecked) { $script:UI.PwText.Text = $script:UI.PwBox.Password }; Update-Ready })
    $ui.PwText.Add_TextChanged({ if ($script:UI.ChkShowPw.IsChecked) { $script:UI.PwBox.Password = $script:UI.PwText.Text }; Update-Ready })
    $ui.ChkShowPw.Add_Click({
            $show = [bool]$script:UI.ChkShowPw.IsChecked
            $script:UI.PwText.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
            $script:UI.PwBox.Visibility = if ($show) { 'Collapsed' } else { 'Visible' }
        })
    $ui.ChkHidden.Add_Click({ Save-Choices })
    $ui.ChkSsh.Add_Click({ Save-Choices })
    $ui.ChkNoIpv6.Add_Click({ Save-Choices })
    $ui.BtnEject.Add_Click({ Invoke-Safely { Start-EjectStick } })
    $ui.CmbLanguage.Add_SelectionChanged({ Save-Choices })
    $ui.CmbUsb.Add_SelectionChanged({ Update-Ready })
    $ui.BtnLookAgain.Add_Click({ Invoke-Safely { Update-UsbList; Set-Status 'Looked for USB sticks again.' 'Soft' } })
    $ui.BtnMake.Add_Click({ Invoke-Safely { Start-MakeUsb } })
    $ui.BtnWifiOnly.Add_Click({ Invoke-Safely { Invoke-WifiOnly } })
    $ui.BtnStopWork.Add_Click({ Invoke-Safely { Stop-Work } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About $window })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } elseif ($e.Key -eq 'F5' -and -not $script:Worker) { $e.Handled = $true; Invoke-Safely { Update-UsbList } } })
    $window.Add_Closing({
            param($s, $e)
            if ($script:Worker) {
                if (-not (Show-AppMessage 'The stick is still being made. Close anyway? It will be only partly made.' -YesText 'Stop and close' -NoText 'Keep going')) { $e.Cancel = $true; return }
                [IO.File]::WriteAllText($script:Worker.CancelPath, 'stop')
            }
            if ($script:Download) { $script:Download.Job.Cancel = $true }
            Save-Choices
        })
    $window.Add_ContentRendered({
            Invoke-Safely { Update-SavedWifi; Update-UsbList; Show-IsoEnd }
            if ($env:USWU_TEST_HOOK) { Invoke-Safely { . $env:USWU_TEST_HOOK } }
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
