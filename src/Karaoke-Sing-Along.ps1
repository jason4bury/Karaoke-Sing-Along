<#
.SYNOPSIS
    Karaoke Sing-Along - Sing along to your karaoke files: CD+G, LRC lyrics with music, MIDI karaoke and karaoke videos.

.DESCRIPTION
    PowerShell/WPF tool for karaoke and singing along to your own music.

    Plays CD+G songs (MP3+G: a .cdg beside its .mp3, or both in a zip), LRC lyrics beside
    their music (with word-by-word timing when the LRC has it), MIDI karaoke (.kar, or .mid
    with words) and karaoke videos. Keeps a queue of singers for a karaoke night and has a
    full-screen sing screen for a TV or second screen.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Karaoke Sing-Along v<version>\" release folders, their zips and
                                        "Karaoke Sing-Along.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Karaoke Sing-Along

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Karaoke Sing-Along v<version>".
$script:AppName     = 'Karaoke Sing-Along'
$script:AppVersion  = '1.06'
$script:Description = 'PowerShell/WPF tool for karaoke and singing along to your own music'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Karaoke-Sing-Along'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Karaoke-Sing-Along'   # taskbar ID; the shortcut made by New-KaraokeSingAlongShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Karaoke Sing-Along v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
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
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
$script:LibraryPath  = Join-Path $script:DataDir 'library.json'   # the songs found last time (so the list is there at once)
$script:KnownPath    = Join-Path $script:DataDir 'songs.json'     # favourites and how often each song was sung
$script:QueuePath    = Join-Path $script:DataDir 'queue.json'     # the karaoke-night queue
$script:TempDir      = Join-Path $env:TEMP $script:AppName         # songs unpacked from zips, MIDI copies
$script:MissesPath   = Join-Path $script:DataDir 'words-not-found.txt'   # songs Get words found no words for (skipped for 30 days)
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}


# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppIcon {
    <# The window icon as a BitmapFrame of the whole .ico, so the taskbar gets its big, solid sizes. #>
    $path = Join-Path $script:AssetsDir 'Karaoke-Sing-Along.ico'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $dec = New-Object Windows.Media.Imaging.IconBitmapDecoder ((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad')
        return ($dec.Frames | Sort-Object { $_.PixelWidth } -Descending | Select-Object -First 1)
    } catch { return (Get-AssetImage 'Karaoke-Sing-Along.ico') }
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look = 'Light'
        Folders = @()            # karaoke folders
        TitleFirst = 'False'     # file names are "Title - Artist" (True) or "Artist - Title" (False)
        Volume = '80'
        AutoNext = 'False'       # start the next queued song by itself
        Singers = @()            # names used before, newest first
        WordsFolder = ''         # where Get words saves the words (.lrc) for your own music
        MusicFolder = ''         # the music folder Get words read last
        Window = ''              # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($p.Name -in 'Folders', 'Singers') { $s[$p.Name] = @($p.Value | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
                else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    # Lists are always written as lists (one folder must not turn into a plain string).
    $o = [ordered]@{}
    foreach ($k in $script:Settings.Keys) {
        if ($k -in 'Folders', 'Singers') { $o[$k] = [object[]]@($script:Settings[$k] | Where-Object { $_ }) } else { $o[$k] = $script:Settings[$k] }
    }
    try { ConvertTo-Json -InputObject ([pscustomobject]$o) -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows). Used from the next start.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:Palette = if ($script:Dark) {
    @{ Page = '#15110E'; Card = '#1E1915'; Line = '#362D26'; ScrollThumb = '#362D26'; Ink = '#F3ECE5'; Soft = '#ADA092'; Accent = '#C49A76'; AccentInk = '#15110E'
       Field = '#110E0B'; Hover = '#29221C'; Select = '#46362A'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#FF7A7A'; Gold = '#FFE14D'; Band = '#1A1512' }
} else {
    @{ Page = '#F8F5F2'; Card = '#FFFFFF'; Line = '#E4DAD1'; ScrollThumb = '#91857A'; Ink = '#21170F'; Soft = '#65574B'; Accent = '#6D4C41'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Hover = '#F4ECE5'; Select = '#E9DBCF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B08A00'; Band = '#F0E9E2' }
}
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('KpDwm' -as [type])) { Add-Type -Namespace '' -Name 'KpDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][KpDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...). #>
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}

# Shared styles: rounded buttons (normal and accent), slim scroll bars, sliders, text boxes,
# tick boxes, drop-down lists and list rows.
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
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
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
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="10,7"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="14"/>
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
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Grid Background="Transparent"><Border Height="5" CornerRadius="2.5" Background="{Accent}" VerticalAlignment="Center"/></Grid></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlRest" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Grid Background="Transparent"><Border Height="5" CornerRadius="2.5" Background="{Line}" VerticalAlignment="Center"/></Grid></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="15" Height="15" Fill="{Card}" Stroke="{Accent}" StrokeThickness="3"/>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Fill" Value="{Accent}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Track x:Name="PART_Track" Height="20">
          <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
          <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
          <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource SlRest}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
        </Track>
      </ControlTemplate></Setter.Value></Setter>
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
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="9,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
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
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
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
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <DockPanel x:Name="MsgInputRow" Margin="0,12,0,0" Visibility="Collapsed">
      <Button x:Name="MsgClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="MsgInput" Height="34"/>
    </DockPanel>
    <WrapPanel x:Name="MsgPicks" Margin="0,8,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; $w.Close() })
    $no.Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Read-AppText {
    <# Asks for a line of text, with optional quick picks (earlier answers) under the box.
       Returns it, or $null when cancelled. #>
    param([string]$Text, [string]$Title = $script:AppName, [string]$Value = '', [string]$YesText = 'OK', [string[]]$Picks = @(),
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $w.FindName('MsgInputRow').Visibility = 'Visible'
    $box = $w.FindName('MsgInput'); $box.Text = $Value
    $clear = $w.FindName('MsgClear')
    $clear.IsEnabled = [bool]$Value
    $box.Add_TextChanged({ $clear.IsEnabled = [bool]$box.Text })
    $clear.Add_Click({ $box.Text = ''; [void]$box.Focus() })
    if ($Picks.Count) {
        $wrap = $w.FindName('MsgPicks'); $wrap.Visibility = 'Visible'
        foreach ($p in $Picks) {
            $b = New-Object Windows.Controls.Button
            $b.Content = $p; $b.Style = $w.FindResource('Small'); $b.Margin = '0,0,6,6'; $b.Tag = $p
            $b.Add_Click({ $box.Text = $this.Tag; [void]$box.Focus(); $box.SelectAll() })
            [void]$wrap.Children.Add($b)
        }
    }
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText; $no.Content = 'Cancel'
    $script:MsgAnswer = $null
    $yes.Add_Click({ $script:MsgAnswer = $box.Text; $w.Close() })
    $no.Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ [void]$box.Focus(); $box.SelectAll() })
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
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Karaoke-Sing-Along.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and data: $script:DataDir"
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
Karaoke Sing-Along plays your karaoke files, or your own music with sing-along words, and shows the words big and clear, lighting up in bright yellow as they're sung. It plays four kinds of karaoke file:
- CD+G (also called MP3+G): the words and pictures from karaoke discs, as a .cdg file beside an .mp3 with the same name, or both inside a .zip.
- LRC: a song (.mp3, .m4a, .wav, .wma or .flac) with a .lrc lyrics file of the same name beside it. LRC files with word-by-word times light up word by word; plain ones light up line by line.
- MIDI karaoke: .kar files, and .mid files that have words in them. They play through Windows' own MIDI sound.
- Karaoke videos: .mp4, .m4v, .mkv, .avi, .wmv and .mov files (the words are already in the picture).
It also lets you sing along with the songs in your own music: see the Sing-along page.
## Setting up
- Add folder... picks a folder with karaoke files in it (subfolders are read too); add as many as you like, and Remove folder takes one off the list (the files aren't touched).
- Look again reads the folders again after you've added songs.
- Song names come from the file names, such as "SF001-01 - Abba - Waterloo": disc and track codes at the front are left out. If your files are named "Title - Artist" instead, change Names to Title - Artist.

=== Singing
## Finding a song
- Find shows only the songs with all the words you type (title, artist, type or file name); Clear empties it.
- Sort puts them in order of artist, title, most sung or type.
- The tabs show All songs, your Favourites (the star), Recently sung and Sing-along (your own music with words from Get words).
- Surprise me picks a song at random from the list you're looking at.
- Show in folder shows the picked song's file in File Explorer.
## Singing
- Sing now (or double-click a song) starts it straight away.
- Play pauses and carries on; Stop ends the song.
- −10 s and +10 s jump 10 seconds back or on, and the bar under the screen goes to any part of the song.
- The volume slider sets how loud it is.
## Words too early or too late
If the words light up a little too late or too early, Words sooner and Words later move them 0.2 seconds at a time (or press ] and [); it's remembered for that song.
Words with only line times (most from Get words) light up a line at a time at a guessed speed, so they can't follow the singer exactly; words with word times light up word by word.
## Sing screen
Sing screen shows the words full screen on a second screen or TV (or on this screen if there's only one), so the singer sees only the words. Esc or a double-click closes it.
## Keys
- Space pauses and plays.
- Left and Right jump 10 seconds.
- ] and [ move the words sooner or later.
- F11 opens or closes the sing screen.

=== Karaoke night
## The queue
- Add to queue... asks who's singing (names you've used before are a click away) and puts them in the queue.
- Play next starts the singer at the top; when a song ends the screen shows who's next.
- Tick "Start the next song by itself" and it starts 10 seconds later on its own.
- Up and Down change the order, Remove takes one out, and Clear queue empties it.
The queue is kept if you close the app.

=== Sing-along
## Get words
Get words... finds the timed words for the songs in your own music, so you can sing along with the original singers (their voices stay in). The words come free from lrclib.net, which needs the internet; nothing else in the app does.
1. The first time, it asks where to keep the words: they go in a folder of their own (Music\Karaoke Words unless you pick another), never beside your music, and your music files are only read, never changed.
2. Then pick your music folder.
## How it works
- It reads each song's artist and title from its tags (or from its file name, or from Artist\Album folders), and saves the words as "Artist - Title.lrc" in a folder for each artist.
- Each one remembers which music file it belongs to, so the song shows in the Sing-along tab with a SING badge.
- Songs it has words for already are skipped, and songs with no words on lrclib.net are skipped for 30 days.
- If you move your music, run Get words again and it finds the new places.
- Stop ends it at any time; next time it carries on where it stopped.

=== More
## Look
The Look button switches between Light, Dark and the same as Windows, from the next start. The singing screen is always dark.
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
'@.Replace('STYLES', $script:Styles)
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

#region CORE
# ---------------------------------------------------------------------------
#  The fast parts, in C#: songs and the song list, finding songs in folders,
#  reading LRC and MIDI words, drawing CD+G graphics, playing MIDI.
# ---------------------------------------------------------------------------
if (-not ('KpCore.Song' -as [type])) {
    # Windows PowerShell 5.1 (.NET Framework) and PowerShell 7 (.NET) keep these parts in
    # different assemblies, and .NET has no JavaScriptSerializer, so each gets its own list
    # and PowerShell 7 compiles the System.Text.Json side of KpCore.Json (CORECLR).
    if ($PSVersionTable.PSEdition -eq 'Core') {
        # The WPF ones by their full path: by name alone PowerShell 7 picks its small stand-in
        # copies, which have no ICollectionView and the like.
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
        $loaded = [AppDomain]::CurrentDomain.GetAssemblies()
        $kpRefs = @(foreach ($n in 'PresentationCore', 'PresentationFramework', 'WindowsBase', 'System.Xaml') { ($loaded | Where-Object { $_.GetName().Name -eq $n } | Select-Object -First 1).Location }) +
            @('System.ObjectModel', 'System.ComponentModel.Primitives', 'System.IO.Compression', 'System.IO.Compression.ZipFile', 'System.Linq', 'System.Collections',
              'System.Collections.Concurrent', 'System.Collections.NonGeneric', 'System.Net.Requests', 'System.Net.Primitives', 'System.Net.WebClient', 'System.Web.HttpUtility',
              'System.Text.Json', 'System.Text.RegularExpressions', 'System.Text.Encoding.Extensions', 'System.Runtime.InteropServices', 'System.Runtime.Extensions',
              'System.Memory', 'System.Threading', 'System.Threading.Thread', 'System.Threading.Tasks', 'System.Diagnostics.Process')
        # HttpWebRequest still works in .NET, it is only marked old (SYSLIB0014), which Add-Type would treat as an error.
        $kpDefine = "#define CORECLR`n#pragma warning disable SYSLIB0014`n"
    } else {
        $kpRefs = @('PresentationCore', 'PresentationFramework', 'WindowsBase', 'System.Xaml', 'System.IO.Compression', 'System.IO.Compression.FileSystem', 'System.Core', 'System.Web.Extensions')
        $kpDefine = ''
    }
    Add-Type -ReferencedAssemblies $kpRefs -TypeDefinition ($kpDefine + @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace KpCore {

/// <summary>One karaoke song in the library.</summary>
public class Song : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    public void Raise(string n) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
    bool fav; int plays; string last;
    public string Title { get; set; }
    public string Artist { get; set; }
    /// <summary>CD+G, Lyrics (LRC), MIDI, Video or Sing-along (your own music with words from Get words).</summary>
    public string Kind { get; set; }
    /// <summary>The music or video file (or, in a zip, its entry name).</summary>
    public string Media { get; set; }
    /// <summary>The .cdg or .lrc file (or, in a zip, its entry name); empty for MIDI and video.</summary>
    public string Words { get; set; }
    /// <summary>The zip the song is in, or empty.</summary>
    public string Zip { get; set; }
    public long ZipLength { get; set; }
    public long ZipTicks { get; set; }
    public string Key { get { return (Kind == "Sing-along" ? Words : string.IsNullOrEmpty(Zip) ? Media : Zip).ToLowerInvariant(); } }
    public string FilePath { get { return string.IsNullOrEmpty(Zip) ? Media : Zip; } }
    public string FileName { get { return Path.GetFileName(FilePath); } }
    public string Badge { get { return Kind == "Lyrics" ? "LRC" : Kind == "Sing-along" ? "SING" : Kind.ToUpperInvariant(); } }
    public string Info {
        get {
            string a = string.IsNullOrEmpty(Artist) ? "" : Artist + "  ·  ";
            return a + FileName;
        }
    }
    public bool Favourite { get { return fav; } set { fav = value; Raise("Favourite"); Raise("Star"); } }
    public string Star { get { return fav ? "" : ""; } }
    public int Plays { get { return plays; } set { plays = value; Raise("Plays"); Raise("Played"); } }
    /// <summary>When it was last sung, yyyy-MM-ddTHH:mm:ss (sorts as text).</summary>
    public string LastSung { get { return last ?? ""; } set { last = value; Raise("LastSung"); Raise("Played"); } }
    public string Played {
        get {
            if (plays == 0) return "Not sung yet";
            DateTime d; string when = DateTime.TryParse(last, CultureInfo.InvariantCulture, DateTimeStyles.None, out d) ? ", last on " + d.ToString("d MMM yyyy", CultureInfo.CurrentCulture) : "";
            return "Sung " + plays + (plays == 1 ? " time" : " times") + when;
        }
    }
    public string Search { get; set; }
    public void MakeSearch() { Search = (Title + " " + Artist + " " + Kind + " " + Badge + " " + FileName).ToLowerInvariant(); }
}

/// <summary>A queued song for a karaoke night: who sings what.</summary>
public class QueueItem : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    string singer; int number;
    public int Number { get { return number; } set { number = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("Number")); } }
    public string Singer { get { return singer; } set { singer = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("Singer")); } }
    public Song Song { get; set; }
    public string What { get { return Song == null ? "" : Song.Title + (string.IsNullOrEmpty(Song.Artist) ? "" : "  ·  " + Song.Artist); } }
}

/// <summary>JSON for the song list and lrclib answers: JavaScriptSerializer in Windows PowerShell 5.1,
/// System.Text.Json in PowerShell 7 (which has no JavaScriptSerializer). Values come back as
/// string, long, double, bool or null either way.</summary>
public static class Json {
#if CORECLR
    public static string Write(List<Dictionary<string, object>> rows) { return System.Text.Json.JsonSerializer.Serialize(rows); }
    public static List<Dictionary<string, object>> ReadRows(string json) {
        var list = new List<Dictionary<string, object>>();
        if (string.IsNullOrWhiteSpace(json)) return null;
        using (var doc = System.Text.Json.JsonDocument.Parse(json)) {
            if (doc.RootElement.ValueKind != System.Text.Json.JsonValueKind.Array) return null;
            foreach (var e in doc.RootElement.EnumerateArray()) {
                if (e.ValueKind != System.Text.Json.JsonValueKind.Object) continue;
                var d = new Dictionary<string, object>();
                foreach (var p in e.EnumerateObject()) d[p.Name] = Value(p.Value);
                list.Add(d);
            }
        }
        return list;
    }
    static object Value(System.Text.Json.JsonElement v) {
        switch (v.ValueKind) {
            case System.Text.Json.JsonValueKind.String: return v.GetString();
            case System.Text.Json.JsonValueKind.Number: long l; if (v.TryGetInt64(out l)) return l; return v.GetDouble();
            case System.Text.Json.JsonValueKind.True: return true;
            case System.Text.Json.JsonValueKind.False: return false;
            case System.Text.Json.JsonValueKind.Null: case System.Text.Json.JsonValueKind.Undefined: return null;
            default: return v.GetRawText();
        }
    }
#else
    static System.Web.Script.Serialization.JavaScriptSerializer Js() { return new System.Web.Script.Serialization.JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }
    public static string Write(List<Dictionary<string, object>> rows) { return Js().Serialize(rows); }
    public static List<Dictionary<string, object>> ReadRows(string json) { return Js().Deserialize<List<Dictionary<string, object>>>(json); }
#endif
}

/// <summary>Saves and loads the song list quickly (a big library can hold tens of thousands of songs).</summary>
public static class Store {
    public static void SaveLibrary(string path, IEnumerable<Song> songs) {
        var rows = songs.Select(s => new Dictionary<string, object> { { "Title", s.Title }, { "Artist", s.Artist }, { "Kind", s.Kind }, { "Media", s.Media },
            { "Words", s.Words }, { "Zip", s.Zip }, { "ZipLength", s.ZipLength }, { "ZipTicks", s.ZipTicks } }).ToList();
        File.WriteAllText(path, Json.Write(rows), new UTF8Encoding(false));
    }
    public static List<Song> LoadLibrary(string path) {
        var list = new List<Song>();
        if (!File.Exists(path)) return list;
        var rows = Json.ReadRows(File.ReadAllText(path, Encoding.UTF8));
        if (rows == null) return list;
        foreach (var r in rows) {
            Song s = new Song { Title = S(r, "Title"), Artist = S(r, "Artist"), Kind = S(r, "Kind"), Media = S(r, "Media"), Words = S(r, "Words"), Zip = S(r, "Zip"), ZipLength = L(r, "ZipLength"), ZipTicks = L(r, "ZipTicks") };
            if (s.Media.Length == 0 || s.Kind.Length == 0) continue;
            s.MakeSearch(); list.Add(s);
        }
        return list;
    }
    static string S(Dictionary<string, object> r, string k) { object o; return r.TryGetValue(k, out o) && o != null ? o.ToString() : ""; }
    static long L(Dictionary<string, object> r, string k) { object o; try { return r.TryGetValue(k, out o) && o != null ? Convert.ToInt64(o, CultureInfo.InvariantCulture) : 0; } catch { return 0; } }
    /// <summary>How many are favourites, how many have been sung, and how many are sing-along songs.</summary>
    public static int[] Counts(IEnumerable<Song> songs) { int f = 0, r = 0, g = 0; foreach (Song s in songs) { if (s.Favourite) f++; if (s.Plays > 0) r++; if (s.Kind == "Sing-along") g++; } return new[] { f, r, g }; }
    /// <summary>"1,234 songs  ·  900 CD+G, 300 LRC, ..."</summary>
    public static string Summary(ICollection<Song> songs) {
        if (songs.Count == 0) return "No songs yet";
        var parts = new List<string>();
        foreach (string k in new[] { "CD+G", "LRC", "MIDI", "VIDEO", "SING" }) {
            int n = songs.Count(s => s.Badge == k);
            if (n > 0) parts.Add(n.ToString("N0", CultureInfo.CurrentCulture) + " " + (k == "VIDEO" ? "video" : k == "SING" ? "sing-along" : k));
        }
        return songs.Count.ToString("N0", CultureInfo.CurrentCulture) + (songs.Count == 1 ? " song" : " songs") + "  ·  " + string.Join(", ", parts);
    }
}

/// <summary>Filters and sorts the song list (fast, in C#).</summary>
public static class View {
    public static void Apply(ICollectionView view, string find, string tab, string sort) {
        string[] words = (find ?? "").ToLowerInvariant().Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
        view.Filter = o => {
            Song s = o as Song; if (s == null) return false;
            if (tab == "Fav" && !s.Favourite) return false;
            if (tab == "Recent" && s.Plays < 1) return false;
            if (tab == "Sing" && s.Kind != "Sing-along") return false;
            foreach (string w in words) if (s.Search.IndexOf(w, StringComparison.Ordinal) < 0) return false;
            return true;
        };
        System.Windows.Data.ListCollectionView lv = view as System.Windows.Data.ListCollectionView;
        if (lv != null) lv.CustomSort = new SongSort(tab == "Recent" ? "Recent" : sort);
    }
}

public class SongSort : System.Collections.IComparer {
    readonly string mode;
    public SongSort(string m) { mode = m; }
    static int Txt(string a, string b) { return string.Compare(a ?? "", b ?? "", StringComparison.CurrentCultureIgnoreCase); }
    public int Compare(object x, object y) {
        Song a = (Song)x, b = (Song)y; int c;
        switch (mode) {
            case "Title": c = Txt(a.Title, b.Title); if (c == 0) c = Txt(a.Artist, b.Artist); return c;
            case "Most": c = b.Plays.CompareTo(a.Plays); if (c == 0) c = Txt(a.Artist, b.Artist); if (c == 0) c = Txt(a.Title, b.Title); return c;
            case "Recent": c = string.CompareOrdinal(b.LastSung, a.LastSung); if (c == 0) c = Txt(a.Title, b.Title); return c;
            case "Kind": c = Txt(a.Kind, b.Kind); if (c == 0) c = Txt(a.Artist, b.Artist); if (c == 0) c = Txt(a.Title, b.Title); return c;
            default: c = Txt(a.Artist, b.Artist); if (c == 0) c = Txt(a.Title, b.Title); return c;
        }
    }
}

/// <summary>Finds the karaoke songs in folders (in the background).</summary>
public class Scanner {
    public static readonly string[] AudioExt = { ".mp3", ".m4a", ".wav", ".wma", ".flac", ".ogg", ".aac" };
    public static readonly string[] VideoExt = { ".mp4", ".m4v", ".mkv", ".avi", ".wmv", ".mov" };
    public volatile bool Done, Stop;
    public volatile int Found, Folders;
    public volatile string Current = "";
    public string Error = "";
    public List<Song> Songs = new List<Song>();
    readonly Dictionary<string, Song> oldZips;
    readonly bool titleFirst;

    public Scanner(bool titleFirst, IEnumerable<Song> previous) {
        this.titleFirst = titleFirst;
        oldZips = new Dictionary<string, Song>(StringComparer.OrdinalIgnoreCase);
        if (previous != null) foreach (Song s in previous) if (!string.IsNullOrEmpty(s.Zip)) oldZips[s.Zip] = s;
    }

    public void Start(string[] roots) { Task.Run(() => { try { foreach (string r in roots) { if (Stop) break; if (Directory.Exists(r)) Walk(r, 0); } } catch (Exception e) { Error = e.Message; } Done = true; }); }

    void Walk(string dir, int depth) {
        if (Stop || depth > 30) return;
        string name = Path.GetFileName(dir);
        if (depth > 0 && (name.StartsWith("$") || name.Equals("System Volume Information", StringComparison.OrdinalIgnoreCase))) return;
        Current = dir; Folders++;
        string[] files;
        try { files = Directory.GetFiles(dir); } catch { return; }
        var groups = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
        foreach (string f in files) {
            string b = Path.Combine(dir, Path.GetFileNameWithoutExtension(f));
            List<string> l; if (!groups.TryGetValue(b, out l)) { l = new List<string>(); groups[b] = l; }
            l.Add(f);
        }
        foreach (var g in groups) {
            if (Stop) return;
            try { Add(g.Key, g.Value); } catch { /* one song that will not go in: skip it */ }
        }
        string[] subs;
        try { subs = Directory.GetDirectories(dir); } catch { return; }
        Array.Sort(subs, StringComparer.OrdinalIgnoreCase);
        foreach (string s in subs) Walk(s, depth + 1);
    }

    static string WithExt(List<string> files, params string[] exts) {
        foreach (string e in exts) foreach (string f in files) if (f.EndsWith(e, StringComparison.OrdinalIgnoreCase)) return f;
        return null;
    }

    void Add(string basePath, List<string> files) {
        string cdg = WithExt(files, ".cdg");
        string lrc = WithExt(files, ".lrc");
        string audio = WithExt(files, AudioExt);
        string baseName = Path.GetFileName(basePath);
        if (cdg != null && audio != null) { Keep(NewSong(baseName, "CD+G", audio, cdg, null)); return; }
        if (lrc != null && audio != null) {
            Song s = NewSong(baseName, "Lyrics", audio, lrc, null);
            string t, a; Lyrics.LrcTags(lrc, out t, out a);
            if (!string.IsNullOrEmpty(t)) s.Title = t;
            if (!string.IsNullOrEmpty(a)) s.Artist = a;
            Keep(s); return;
        }
        if (lrc != null && cdg == null) {
            // Words from Get words: the .lrc lives in the words folder and its [audio:] tag says where the music is
            string mp = Lyrics.LrcAudio(lrc);
            if (mp.Length > 0 && File.Exists(mp)) {
                Song s = NewSong(baseName, "Sing-along", mp, lrc, null);
                string t, a; Lyrics.LrcTags(lrc, out t, out a);
                if (!string.IsNullOrEmpty(t)) s.Title = t;
                if (!string.IsNullOrEmpty(a)) s.Artist = a;
                Keep(s); return;
            }
        }
        string kar = WithExt(files, ".kar");
        if (kar != null) { Keep(NewSong(baseName, "MIDI", kar, "", null)); return; }
        string mid = WithExt(files, ".mid", ".midi");
        if (mid != null && Lyrics.MidiHasLyrics(mid)) { Keep(NewSong(baseName, "MIDI", mid, "", null)); return; }
        string video = WithExt(files, VideoExt);
        if (video != null && cdg == null) { Keep(NewSong(baseName, "Video", video, "", null)); return; }
        string zip = WithExt(files, ".zip");
        if (zip != null) AddZip(zip, baseName);
    }

    void AddZip(string zip, string baseName) {
        FileInfo fi = new FileInfo(zip);
        Song old;
        if (oldZips.TryGetValue(zip, out old) && old.ZipLength == fi.Length && old.ZipTicks == fi.LastWriteTimeUtc.Ticks) {
            Keep(NewSong(baseName, old.Kind, old.Media, old.Words, zip, fi)); return;
        }
        using (ZipArchive za = ZipFile.OpenRead(zip)) {
            string cdg = null, audio = null;
            foreach (ZipArchiveEntry e in za.Entries) {
                string n = e.FullName;
                if (n.EndsWith(".cdg", StringComparison.OrdinalIgnoreCase)) { if (cdg == null) cdg = n; }
                else if (AudioExt.Any(x => n.EndsWith(x, StringComparison.OrdinalIgnoreCase))) { if (audio == null || n.EndsWith(".mp3", StringComparison.OrdinalIgnoreCase)) audio = n; }
            }
            if (cdg != null && audio != null) Keep(NewSong(baseName, "CD+G", audio, cdg, zip, fi));
        }
    }

    Song NewSong(string baseName, string kind, string media, string words, string zip, FileInfo fi = null) {
        string t, a; Names.Parse(baseName, titleFirst, out t, out a);
        Song s = new Song { Title = t, Artist = a, Kind = kind, Media = media, Words = words ?? "", Zip = zip ?? "" };
        if (fi != null) { s.ZipLength = fi.Length; s.ZipTicks = fi.LastWriteTimeUtc.Ticks; }
        return s;
    }

    void Keep(Song s) { s.MakeSearch(); lock (Songs) Songs.Add(s); Found++; }
}

/// <summary>Reads the artist, title, album and length of a music file (ID3 tags in MP3s; other files give nothing).</summary>
public static class Tags {
    public static void Read(string path, out string artist, out string title, out string album, out double seconds) {
        artist = ""; title = ""; album = ""; seconds = 0;
        string albumArtist = "";
        try {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
                byte[] h = new byte[10];
                long audioStart = 0;
                if (fs.Read(h, 0, 10) == 10 && h[0] == 'I' && h[1] == 'D' && h[2] == '3' && h[3] >= 2 && h[3] <= 4) {
                    int size = (h[6] << 21) | (h[7] << 14) | (h[8] << 7) | h[9];
                    audioStart = 10 + size + ((h[5] & 0x10) != 0 ? 10 : 0);
                    byte[] tag = new byte[Math.Min(size, 4 * 1024 * 1024)];
                    int got = fs.Read(tag, 0, tag.Length);
                    Frames(tag, got, h[3], (h[5] & 0x40) != 0, ref artist, ref title, ref album, ref albumArtist, ref seconds);
                }
                bool v1 = false;
                if (fs.Length > 128) {
                    fs.Seek(-128, SeekOrigin.End);
                    byte[] t = new byte[128];
                    if (fs.Read(t, 0, 128) == 128 && t[0] == 'T' && t[1] == 'A' && t[2] == 'G') {
                        v1 = true;
                        Encoding lat = Encoding.GetEncoding(28591);
                        if (title.Length == 0) title = lat.GetString(t, 3, 30).Split('\0')[0].Trim();
                        if (artist.Length == 0) artist = lat.GetString(t, 33, 30).Split('\0')[0].Trim();
                        if (album.Length == 0) album = lat.GetString(t, 63, 30).Split('\0')[0].Trim();
                    }
                }
                if (artist.Length == 0) artist = albumArtist;
                if (seconds <= 0 && path.EndsWith(".mp3", StringComparison.OrdinalIgnoreCase)) seconds = Mp3Seconds(fs, audioStart, v1);
            }
        } catch { /* unreadable tags: keep the file-name details */ }
    }

    static void Frames(byte[] tag, int len, int ver, bool ext, ref string artist, ref string title, ref string album, ref string albumArtist, ref double seconds) {
        int pos = 0;
        if (ext && len > 4) pos = ver == 4 ? Syncsafe(tag, 0) : (Big(tag, 0) + 4);
        int idLen = ver == 2 ? 3 : 4, hdr = ver == 2 ? 6 : 10;
        while (pos >= 0 && pos + hdr <= len) {
            if (tag[pos] == 0) break;
            string id = Encoding.ASCII.GetString(tag, pos, idLen);
            int size = ver == 2 ? (tag[pos + 3] << 16) | (tag[pos + 4] << 8) | tag[pos + 5] : ver == 4 ? Syncsafe(tag, pos + 4) : Big(tag, pos + 4);
            int start = pos + hdr;
            if (size <= 0 || start + size > len) break;
            switch (id) {
                case "TPE1": case "TP1": artist = Text(tag, start, size); break;
                case "TPE2": case "TP2": albumArtist = Text(tag, start, size); break;
                case "TIT2": case "TT2": title = Text(tag, start, size); break;
                case "TALB": case "TAL": album = Text(tag, start, size); break;
                case "TLEN": case "TLE":
                    double ms; if (double.TryParse(Text(tag, start, size), NumberStyles.Float, CultureInfo.InvariantCulture, out ms) && ms > 0) seconds = ms / 1000.0;
                    break;
            }
            pos = start + size;
        }
    }

    static int Big(byte[] b, int i) { return (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]; }
    static int Syncsafe(byte[] b, int i) { return ((b[i] & 0x7F) << 21) | ((b[i + 1] & 0x7F) << 14) | ((b[i + 2] & 0x7F) << 7) | (b[i + 3] & 0x7F); }

    static string Text(byte[] b, int off, int n) {
        if (n < 2) return "";
        int enc = b[off]; off++; n--;
        string s;
        if (enc == 1) {
            if (n >= 2 && b[off] == 0xFE && b[off + 1] == 0xFF) s = Encoding.BigEndianUnicode.GetString(b, off + 2, n - 2);
            else if (n >= 2 && b[off] == 0xFF && b[off + 1] == 0xFE) s = Encoding.Unicode.GetString(b, off + 2, n - 2);
            else s = Encoding.Unicode.GetString(b, off, n);
        }
        else if (enc == 2) s = Encoding.BigEndianUnicode.GetString(b, off, n);
        else if (enc == 3) s = Encoding.UTF8.GetString(b, off, n);
        else s = Encoding.GetEncoding(28591).GetString(b, off, n);
        return s.Split('\0')[0].Trim();
    }

    static readonly int[] Rate1 = { 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 };
    static readonly int[] Rate2 = { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 };
    static readonly int[] Hz = { 44100, 48000, 32000 };

    /// <summary>How long an MP3 plays, from its first frame (exact for VBR files with a Xing/Info header, close for the rest).</summary>
    static double Mp3Seconds(FileStream fs, long start, bool v1) {
        byte[] b = new byte[65536];
        fs.Seek(start, SeekOrigin.Begin);
        int n = fs.Read(b, 0, b.Length);
        for (int i = 0; i + 4 < n; i++) {
            if (b[i] != 0xFF || (b[i + 1] & 0xE0) != 0xE0) continue;
            int ver = (b[i + 1] >> 3) & 3, layer = (b[i + 1] >> 1) & 3, br = b[i + 2] >> 4, sr = (b[i + 2] >> 2) & 3;
            if (ver == 1 || layer != 1 || br == 0 || br == 15 || sr == 3) continue;
            bool mpeg1 = ver == 3;
            int hz = Hz[sr] / (mpeg1 ? 1 : ver == 2 ? 2 : 4);
            int kbps = (mpeg1 ? Rate1 : Rate2)[br];
            int perFrame = mpeg1 ? 1152 : 576;
            bool mono = (b[i + 3] >> 6) == 3;
            int side = mpeg1 ? (mono ? 17 : 32) : (mono ? 9 : 17);
            int x = i + 4 + side;
            if (x + 12 < n) {
                string tag = Encoding.ASCII.GetString(b, x, 4);
                if ((tag == "Xing" || tag == "Info") && (b[x + 7] & 1) != 0) { int frames = Big(b, x + 8); if (frames > 0) return (double)frames * perFrame / hz; }
            }
            int v = i + 4 + 32;
            if (v + 18 < n && Encoding.ASCII.GetString(b, v, 4) == "VBRI") { int frames = Big(b, v + 14); if (frames > 0) return (double)frames * perFrame / hz; }
            long bytes = fs.Length - start - i - (v1 ? 128 : 0);
            return bytes * 8.0 / (kbps * 1000.0);
        }
        return 0;
    }
}

/// <summary>
/// Get words: finds the timed words (synced LRC) for songs in your own music on lrclib.net (free, no key needed)
/// and saves each as an .lrc in the words folder, with an [audio:] tag saying which music file it belongs to.
/// Music files are only read, never changed.
/// </summary>
public class WordsFetcher {
    public volatile bool Done, Stop;
    public volatile int Total, Checked, Saved, Had, Missed, Skipped, NoName;
    public volatile string Current = "", Error = "";
    /// <summary>Songs it found words for, and songs it didn't ("Artist - Title").</summary>
    public List<string> FoundList = new List<string>(), MissedList = new List<string>();
    public string Api = "https://lrclib.net/api/search";
    public int Pause = 300;
    readonly string wordsDir, missesPath, agent;
    readonly bool titleFirst;

    public WordsFetcher(string wordsDir, string missesPath, string agent, bool titleFirst) {
        this.wordsDir = wordsDir; this.missesPath = missesPath; this.agent = agent; this.titleFirst = titleFirst;
    }

    public void Start(string musicDir) {
        Task.Run(() => { try { Run(musicDir); } catch (Exception e) { Error = e.Message; } Done = true; });
    }

    void Run(string musicDir) {
        try { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12; } catch { /* TLS 1.2 already on */ }
        Directory.CreateDirectory(wordsDir);
        Current = "Reading the words you already have...";
        var have = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (string l in Safe(() => Directory.GetFiles(wordsDir, "*.lrc", SearchOption.AllDirectories))) { string a = Lyrics.LrcAudio(l); if (a.Length > 0) have.Add(a); }
        var misses = LoadMisses();
        Current = "Looking through your music...";
        var files = new List<string>();
        Collect(musicDir.TrimEnd('\\'), files, 0);
        files.Sort(StringComparer.OrdinalIgnoreCase);
        Total = files.Count;
        int fails = 0;
        foreach (string f in files) {
            if (Stop) break;
            Current = Path.GetFileName(f);
            try {
                if (have.Contains(f)) { Had++; continue; }
                DateTime when;
                if (misses.TryGetValue(f, out when) && (DateTime.Now - when).TotalDays < 30) { Skipped++; continue; }
                string artist, title, album; double secs;
                Describe(f, musicDir, out artist, out title, out album, out secs);
                if (artist.Length == 0 || title.Length == 0) { NoName++; continue; }
                string name = artist + " - " + title;
                string target = Path.Combine(wordsDir, Clean(artist), Clean(name) + ".lrc");
                if (File.Exists(target)) {
                    string old = Lyrics.LrcAudio(target);
                    if (old.Length > 0 && File.Exists(old)) { Had++; continue; }   // the same song, another copy of it
                    // The music it was saved for has moved: point the words at this copy
                    string text = Lyrics.ReadText(target);
                    text = Regex.Replace(text, @"^\[audio:.*\]\s*$", "[audio:" + f + "]", RegexOptions.Multiline | RegexOptions.IgnoreCase);
                    File.WriteAllText(target, text, new UTF8Encoding(false));
                    Had++; continue;
                }
                string json = Get(Api + "?track_name=" + Uri.EscapeDataString(title) + "&artist_name=" + Uri.EscapeDataString(artist));
                if (json == null) {
                    if (++fails >= 3) { Error = "Couldn't reach lrclib.net (is the internet on?)"; break; }
                    continue;
                }
                fails = 0;
                string synced = Pick(json, artist, title, album, secs);
                if (synced == null) { misses[f] = DateTime.Now; Missed++; lock (MissedList) MissedList.Add(name); }
                else {
                    Directory.CreateDirectory(Path.GetDirectoryName(target));
                    var sb = new StringBuilder();
                    sb.Append("[ar:").Append(artist).Append("]\n[ti:").Append(title).Append("]\n");
                    if (album.Length > 0) sb.Append("[al:").Append(album).Append("]\n");
                    sb.Append("[by:lrclib.net]\n[audio:").Append(f).Append("]\n");
                    sb.Append(synced.Replace("\r\n", "\n").Trim()).Append("\n");
                    File.WriteAllText(target, sb.ToString(), new UTF8Encoding(false));
                    have.Add(f); Saved++; lock (FoundList) FoundList.Add(name);
                }
                if (Pause > 0) Thread.Sleep(Pause);
            } catch (Exception e) { Error = e.Message; }
            finally { Checked++; if (Checked % 25 == 0) SaveMisses(misses); }
        }
        SaveMisses(misses);
        Current = "";
    }

    static IEnumerable<string> Safe(Func<IEnumerable<string>> f) { try { return f(); } catch { return new string[0]; } }

    void Collect(string dir, List<string> files, int depth) {
        if (Stop || depth > 30) return;
        string name = Path.GetFileName(dir);
        if (depth > 0 && (name.StartsWith("$") || name.Equals("System Volume Information", StringComparison.OrdinalIgnoreCase))) return;
        if (string.Equals(dir.TrimEnd('\\'), wordsDir.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return;
        foreach (string f in Safe(() => Directory.GetFiles(dir)))
            if (Scanner.AudioExt.Any(x => f.EndsWith(x, StringComparison.OrdinalIgnoreCase))) {
                // A karaoke track (music with its own .cdg or .lrc beside it) already has words
                string b = Path.Combine(dir, Path.GetFileNameWithoutExtension(f));
                if (!File.Exists(b + ".cdg") && !File.Exists(b + ".lrc")) files.Add(f);
            }
        foreach (string s in Safe(() => Directory.GetDirectories(dir))) Collect(s, files, depth + 1);
    }

    /// <summary>The song's artist and title: from its tags, else its file name, else its Artist\Album\ folders.</summary>
    void Describe(string f, string root, out string artist, out string title, out string album, out double secs) {
        Tags.Read(f, out artist, out title, out album, out secs);
        if (artist.Length == 0 || title.Length == 0) {
            string t, a; Names.Parse(Path.GetFileNameWithoutExtension(f), titleFirst, out t, out a);
            t = Regex.Replace(t, @"^\d{1,3}[\s._-]+", "").Trim();
            if (title.Length == 0) title = t;
            if (artist.Length == 0) artist = a;
            if (artist.Length == 0) {
                // Music\Artist\Album\01 Song.mp3
                DirectoryInfo albumDir = Directory.GetParent(f), artistDir = albumDir == null ? null : albumDir.Parent;
                string r = root.TrimEnd('\\');
                if (artistDir != null && artistDir.FullName.Length > r.Length && artistDir.FullName.StartsWith(r, StringComparison.OrdinalIgnoreCase)) {
                    artist = artistDir.Name;
                    if (album.Length == 0) album = albumDir.Name;
                }
            }
        }
    }

    /// <summary>The best synced words in an lrclib search result: same artist and title, about the same length.</summary>
    public static string Pick(string json, string artist, string title, string album, double secs) {
        var rows = Json.ReadRows(json);
        if (rows == null) return null;
        string na = Norm(artist), nt = Norm(Regex.Replace(title, @"\s*[\(\[].*?[\)\]]", "")), nl = Norm(album);
        if (nt.Length == 0) nt = Norm(title);
        string best = null; double bestScore = double.MaxValue;
        foreach (var r in rows) {
            object o;
            if (r.TryGetValue("instrumental", out o) && o is bool && (bool)o) continue;
            string synced = r.TryGetValue("syncedLyrics", out o) && o != null ? o.ToString() : "";
            if (synced.Trim().Length == 0) continue;
            string ra = Norm(r.TryGetValue("artistName", out o) && o != null ? o.ToString() : "");
            string rt = Norm(r.TryGetValue("trackName", out o) && o != null ? o.ToString() : "");
            if (!(ra.Contains(na) || na.Contains(ra)) || ra.Length == 0) continue;
            if (!(rt.Contains(nt) || nt.Contains(rt)) || rt.Length == 0) continue;
            double dur = 0;
            try { if (r.TryGetValue("duration", out o) && o != null) dur = Convert.ToDouble(o, CultureInfo.InvariantCulture); } catch { /* no usable length: match on names only */ }
            double score = 0;
            if (secs > 0 && dur > 0) { double d = Math.Abs(dur - secs); if (d > 8) continue; score += d; }
            if (rt != nt) score += 5;
            string rl = Norm(r.TryGetValue("albumName", out o) && o != null ? o.ToString() : "");
            if (nl.Length > 0 && rl != nl) score += 2;
            if (score < bestScore) { bestScore = score; best = synced; }
        }
        return best;
    }

    static string Norm(string s) {
        s = (s ?? "").ToLowerInvariant().Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder();
        foreach (char c in s) if (char.IsLetterOrDigit(c)) sb.Append(c);
        string r = sb.ToString();
        return r.StartsWith("the") && r.Length > 6 ? r.Substring(3) : r;
    }

    static string Clean(string s) {
        foreach (char c in Path.GetInvalidFileNameChars()) s = s.Replace(c, '_');
        s = s.Trim().TrimEnd('.');
        return s.Length > 120 ? s.Substring(0, 120).Trim() : (s.Length == 0 ? "_" : s);
    }

    string Get(string url) {
        for (int tries = 0; tries < 4; tries++) {
            if (Stop) return null;
            try {
                HttpWebRequest q = (HttpWebRequest)WebRequest.Create(url);
                q.UserAgent = agent; q.Accept = "application/json"; q.Timeout = 20000; q.ReadWriteTimeout = 20000;
                using (WebResponse resp = q.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8)) return sr.ReadToEnd();
            } catch (WebException e) {
                HttpWebResponse hr = e.Response as HttpWebResponse;
                if (hr != null && hr.StatusCode == HttpStatusCode.NotFound) return "[]";
                if (hr != null && (int)hr.StatusCode == 429) { Thread.Sleep(10000 * (tries + 1)); continue; }
                if (tries < 1) { Thread.Sleep(2000); continue; }
                return null;
            }
        }
        return null;
    }

    Dictionary<string, DateTime> LoadMisses() {
        var d = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        try {
            if (File.Exists(missesPath))
                foreach (string l in File.ReadAllLines(missesPath, Encoding.UTF8)) {
                    string[] p = l.Split('\t'); DateTime t;
                    if (p.Length == 2 && DateTime.TryParseExact(p[0], "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out t)) d[p[1]] = t;
                }
        } catch { /* no list yet, or unreadable: start a new one */ }
        return d;
    }

    void SaveMisses(Dictionary<string, DateTime> d) {
        try { File.WriteAllLines(missesPath, d.Where(k => (DateTime.Now - k.Value).TotalDays < 30).Select(k => k.Value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + "\t" + k.Key), new UTF8Encoding(false)); } catch { /* only a reminder list: asks again next time */ }
    }

    /// <summary>Forget the songs it couldn't find, so the next Get words asks again.</summary>
    public static void ForgetMisses(string path) { try { if (File.Exists(path)) File.Delete(path); } catch { /* best effort: the file may already be gone */ } }
}

public static class Names {
    // Disc and track codes that karaoke file names often start with: SF001-01, SC8123-05, DK 1234, 01, ...
    static readonly Regex Code = new Regex(@"^(?=.*\d)[A-Za-z]{0,8}[ _.-]?\d{1,7}([ _.-]*\d{1,3})?[A-Za-z]?$", RegexOptions.Compiled);
    public static void Parse(string baseName, bool titleFirst, out string title, out string artist) {
        string n = baseName.Trim();
        if (n.IndexOf(' ') < 0 && n.IndexOf('_') >= 0) n = n.Replace('_', ' ');
        List<string> parts = Regex.Split(n, @"\s+[-–—]\s+|\s*_-_\s*").Select(p => p.Trim()).Where(p => p.Length > 0).ToList();
        while (parts.Count > 1 && Code.IsMatch(parts[0])) parts.RemoveAt(0);
        if (parts.Count > 2 && Code.IsMatch(parts[parts.Count - 1])) parts.RemoveAt(parts.Count - 1);
        if (parts.Count >= 2) {
            if (titleFirst) { title = parts[0]; artist = string.Join(" - ", parts.Skip(1)); }
            else { artist = parts[0]; title = string.Join(" - ", parts.Skip(1)); }
        } else { title = parts.Count == 1 ? parts[0] : baseName; artist = ""; }
    }
}

/// <summary>A word (or syllable) of a lyric line and when it is sung, in milliseconds.</summary>
public class Word { public double T; public string Text; }

public class Line {
    public double Start, End;
    /// <summary>When the last word has been sung (for showing gaps).</summary>
    public double SungEnd;
    public bool Timed;
    public List<Word> Words = new List<Word>();
    public string Text { get { return string.Concat(Words.Select(w => w.Text)).Trim(); } }
    string raw;
    public string Raw { get { if (raw == null) raw = string.Concat(Words.Select(w => w.Text)); return raw; } }

    /// <summary>How much of the line (0..1 of its width) has been sung at time t, measured with the given font.</summary>
    public double Wipe(double t, System.Windows.Media.Typeface tf, double size) {
        if (t < Start) return 0;
        if (t >= SungEnd) return 1;
        string all = Raw; string lead = all.Substring(0, all.Length - all.TrimStart().Length);
        double full = Width(all.Trim(), tf, size); if (full <= 0) return 1;
        if (!Timed) return Math.Max(0, Math.Min(1, (t - Start) / Math.Max(1, SungEnd - Start)));
        int i = Words.Count - 1;
        while (i > 0 && Words[i].T > t) i--;
        string before = string.Concat(Words.Take(i).Select(w => w.Text));
        double next = i + 1 < Words.Count ? Words[i + 1].T : SungEnd;
        double dur = Math.Min(Math.Max(next - Words[i].T, 1), 1500);
        double frac = Math.Max(0, Math.Min(1, (t - Words[i].T) / dur));
        string b2 = before.Length >= lead.Length ? before.Substring(lead.Length) : "";
        string cur = Words[i].Text; if (b2.Length == 0) cur = cur.TrimStart();
        double w0 = Width(b2, tf, size), w1 = Width(b2 + cur, tf, size);
        return Math.Max(0, Math.Min(1, (w0 + (w1 - w0) * frac) / full));
    }
    static double Width(string s, System.Windows.Media.Typeface tf, double size) {
        if (string.IsNullOrEmpty(s)) return 0;
        var ft = new System.Windows.Media.FormattedText(s.Replace(' ', ' '), CultureInfo.CurrentCulture, System.Windows.FlowDirection.LeftToRight, tf, size, System.Windows.Media.Brushes.White, 1.0);
        return ft.WidthIncludingTrailingWhitespace;
    }
}

public static class Lyrics {
    static readonly Regex TimeTag = new Regex(@"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]");
    static readonly Regex WordTag = new Regex(@"<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>");

    public static string ReadText(string path) {
        byte[] b = File.ReadAllBytes(path);
        string s;
        try { s = new UTF8Encoding(false, true).GetString(b); }
        catch (DecoderFallbackException) { s = Encoding.GetEncoding(1252).GetString(b); }
        if (s.Length > 0 && s[0] == '﻿') s = s.Substring(1);
        if (b.Length > 1 && b[0] == 0xFF && b[1] == 0xFE) s = Encoding.Unicode.GetString(b, 2, b.Length - 2);
        return s;
    }

    static double Ms(Match m) {
        double frac = 0;
        if (m.Groups[3].Success) { string f = m.Groups[3].Value; frac = double.Parse(f, CultureInfo.InvariantCulture) / Math.Pow(10, f.Length) * 1000; }
        return int.Parse(m.Groups[1].Value) * 60000.0 + int.Parse(m.Groups[2].Value) * 1000.0 + frac;
    }

    public static void LrcTags(string path, out string title, out string artist) {
        title = ""; artist = "";
        try {
            foreach (string l in ReadText(path).Split('\n').Take(40)) {
                Match m = Regex.Match(l.Trim(), @"^\[(ti|ar):(.*)\]$", RegexOptions.IgnoreCase);
                if (!m.Success) continue;
                if (m.Groups[1].Value.ToLowerInvariant() == "ti") title = m.Groups[2].Value.Trim(); else artist = m.Groups[2].Value.Trim();
            }
        } catch { /* unreadable words file: no title or artist from it */ }
    }

    /// <summary>The music file an LRC from Get words belongs to (its [audio:] tag), or "".</summary>
    public static string LrcAudio(string path) {
        try {
            foreach (string l in ReadText(path).Split('\n').Take(40)) {
                Match m = Regex.Match(l.Trim(), @"^\[audio:(.*)\]$", RegexOptions.IgnoreCase);
                if (m.Success) return m.Groups[1].Value.Trim();
            }
        } catch { /* unreadable words file: no song named in it */ }
        return "";
    }

    /// <summary>Reads an LRC file: line times [mm:ss.xx] and, in enhanced LRC, word times &lt;mm:ss.xx&gt;.</summary>
    public static List<Line> ReadLrc(string path) { return ParseLrc(ReadText(path)); }

    public static List<Line> ParseLrc(string text) {
        double offset = 0;
        var lines = new List<Line>();
        var marks = new List<double>();   // every line time, empty lines too (they end the line before)
        foreach (string raw in text.Split('\n')) {
            string l = raw.TrimEnd('\r');
            Match om = Regex.Match(l.Trim(), @"^\[offset:\s*([+-]?\d+)\]$", RegexOptions.IgnoreCase);
            if (om.Success) { offset = double.Parse(om.Groups[1].Value, CultureInfo.InvariantCulture); continue; }
            var times = new List<double>(); int pos = 0;
            while (true) {
                Match m = TimeTag.Match(l, pos);
                if (!m.Success || m.Index != pos) break;
                times.Add(Ms(m)); pos = m.Index + m.Length;
                while (pos < l.Length && l[pos] == ' ' && pos + 1 < l.Length && l[pos + 1] == '[') pos++;
            }
            if (times.Count == 0) continue;
            string rest = l.Substring(pos);
            foreach (double t0 in times) {
                marks.Add(t0);
                if (rest.Trim().Length == 0) continue;
                Line line = new Line { Start = t0 };
                MatchCollection wm = WordTag.Matches(rest);
                if (wm.Count == 0) { line.Words.Add(new Word { T = t0, Text = rest.Trim() }); }
                else {
                    line.Timed = true;
                    string first = rest.Substring(0, wm[0].Index);
                    if (first.Trim().Length > 0) line.Words.Add(new Word { T = t0, Text = first });
                    for (int i = 0; i < wm.Count; i++) {
                        int s = wm[i].Index + wm[i].Length;
                        int e = i + 1 < wm.Count ? wm[i + 1].Index : rest.Length;
                        string w = rest.Substring(s, e - s);
                        if (w.Length == 0) { if (i == wm.Count - 1) line.SungEnd = Ms(wm[i]); continue; }
                        if (w.Trim().Length == 0 && i == wm.Count - 1) { line.SungEnd = Ms(wm[i]); continue; }
                        line.Words.Add(new Word { T = Ms(wm[i]), Text = w });
                    }
                    if (line.Words.Count == 0) continue;
                    if (line.Words[0].T > t0 && first.Trim().Length == 0) line.Start = Math.Min(t0, line.Words[0].T);
                }
                lines.Add(line);
            }
        }
        lines = lines.OrderBy(x => x.Start).ToList();
        marks.Sort();
        foreach (Line ln in lines) {
            ln.Start -= offset; foreach (Word w in ln.Words) w.T -= offset; if (ln.SungEnd > 0) ln.SungEnd -= offset;
        }
        for (int i = 0; i < lines.Count; i++) {
            Line ln = lines[i];
            double nextMark = double.MaxValue;
            foreach (double m in marks) if (m - offset > ln.Start + 1) { nextMark = m - offset; break; }
            ln.End = nextMark == double.MaxValue ? ln.Start + 6000 : nextMark;
            Finish(ln);
        }
        return lines;
    }

    static void Finish(Line ln) {
        if (ln.Timed) {
            double last = ln.Words[ln.Words.Count - 1].T;
            if (ln.SungEnd <= last) ln.SungEnd = Math.Min(ln.End, last + Math.Max(400, Math.Min(1500, ln.Words[ln.Words.Count - 1].Text.Trim().Length * 160)));
        } else {
            // Only line times: guess how long the line takes to sing from its syllables (about 4 a second).
            // When the next line follows soon after, the singer usually fills most of the gap, so use that.
            double guess = Math.Max(900, Syllables(ln.Text) * 250);
            double gap = ln.End - ln.Start;
            double sung = gap <= guess * 1.6 ? gap * 0.9 : guess;
            ln.SungEnd = ln.Start + Math.Max(300, Math.Min(sung, gap - 150));
        }
        if (ln.SungEnd > ln.End) ln.SungEnd = ln.End;
    }

    /// <summary>About how many syllables a line has (groups of vowels in each word).</summary>
    public static int Syllables(string text) {
        int n = 0;
        foreach (string w in Regex.Split(text.ToLowerInvariant(), @"[^\p{L}\p{N}']+")) {
            if (w.Length == 0) continue;
            int k = Regex.Matches(w, "[aeiouyàáâãäåèéêëìíîïòóôõöùúûüý]+").Count;
            if (k > 1 && w.EndsWith("e") && !w.EndsWith("le")) k--;
            n += Math.Max(1, k);
        }
        return n;
    }

    // ------------------------------------------------------------------ MIDI / KAR
    class Ev { public long Tick; public int Track; public int Type; public string Text; }

    static int VarLen(byte[] d, ref int p) { int v = 0; for (int i = 0; i < 4 && p < d.Length; i++) { byte b = d[p++]; v = (v << 7) | (b & 0x7F); if ((b & 0x80) == 0) break; } return v; }

    /// <summary>Reads the text events and tempo changes of a MIDI file; returns false if it isn't one.</summary>
    static bool ReadMidiEvents(byte[] d, List<Ev> texts, List<long[]> tempos, out int division, out long lastTick, out int notes) {
        division = 480; lastTick = 0; notes = 0;
        if (d.Length < 14 || d[0] != 'M' || d[1] != 'T' || d[2] != 'h' || d[3] != 'd') return false;
        int hlen = (d[4] << 24) | (d[5] << 16) | (d[6] << 8) | d[7];
        int ntr = (d[10] << 8) | d[11];
        division = (d[12] << 8) | d[13];
        int p = 8 + hlen;
        Encoding enc = Encoding.GetEncoding(1252);
        for (int tr = 0; tr < ntr && p + 8 <= d.Length; tr++) {
            if (!(d[p] == 'M' && d[p + 1] == 'T' && d[p + 2] == 'r' && d[p + 3] == 'k')) break;
            int len = (d[p + 4] << 24) | (d[p + 5] << 16) | (d[p + 6] << 8) | d[p + 7];
            int q = p + 8, end = Math.Min(d.Length, q + len);
            long tick = 0; int status = 0;
            while (q < end) {
                tick += VarLen(d, ref q);
                if (q >= end) break;
                int b = d[q];
                if (b == 0xFF) {
                    int type = d[q + 1]; q += 2; int ml = VarLen(d, ref q);
                    if (q + ml > end) break;
                    if (type == 0x51 && ml >= 3) tempos.Add(new long[] { tick, (d[q] << 16) | (d[q + 1] << 8) | d[q + 2] });
                    else if (type == 0x01 || type == 0x05) texts.Add(new Ev { Tick = tick, Track = tr, Type = type, Text = enc.GetString(d, q, ml) });
                    q += ml;
                } else if (b == 0xF0 || b == 0xF7) { q++; int sl = VarLen(d, ref q); q += sl; }
                else {
                    if ((b & 0x80) != 0) { status = b; q++; }
                    int hi = status & 0xF0;
                    if (hi == 0x90 && q + 1 < end && d[q + 1] > 0) notes++;
                    q += (hi == 0xC0 || hi == 0xD0) ? 1 : 2;
                }
            }
            if (tick > lastTick) lastTick = tick;
            p = end;
        }
        return true;
    }

    static List<Ev> PickLyrics(List<Ev> texts) {
        var lyr = texts.Where(e => e.Type == 5 && e.Text.Length > 0).ToList();
        if (lyr.Count >= 8) {
            int best = lyr.GroupBy(e => e.Track).OrderByDescending(g => g.Count()).First().Key;
            return lyr.Where(e => e.Track == best).OrderBy(e => e.Tick).ToList();
        }
        var txt = texts.Where(e => e.Type == 1 && e.Text.Length > 0 && e.Text[0] != '@' && e.Text[0] != '%').ToList();
        if (txt.Count >= 8) {
            int best = txt.GroupBy(e => e.Track).OrderByDescending(g => g.Count()).First().Key;
            return txt.Where(e => e.Track == best).OrderBy(e => e.Tick).ToList();
        }
        return new List<Ev>();
    }

    public static bool MidiHasLyrics(string path) {
        try {
            var t = new List<Ev>(); var tp = new List<long[]>(); int div, n; long last;
            return ReadMidiEvents(File.ReadAllBytes(path), t, tp, out div, out last, out n) && PickLyrics(t).Count >= 8;
        } catch { return false; }
    }

    /// <summary>Reads the words of a MIDI karaoke file (.kar, or .mid with lyrics), timed in milliseconds.</summary>
    public static List<Line> ReadMidi(string path, out string title, out string artist, out double lengthMs) {
        title = ""; artist = ""; lengthMs = 0;
        var texts = new List<Ev>(); var tempos = new List<long[]>(); int division, notes; long lastTick;
        var lines = new List<Line>();
        if (!ReadMidiEvents(File.ReadAllBytes(path), texts, tempos, out division, out lastTick, out notes)) return lines;
        var heads = texts.Where(e => e.Type == 1 && e.Text.StartsWith("@T")).Select(e => e.Text.Substring(2).Trim()).Where(s => s.Length > 0).ToList();
        if (heads.Count > 0) title = heads[0];
        if (heads.Count > 1) artist = heads[1];
        tempos = tempos.OrderBy(x => x[0]).ToList();
        Func<long, double> toMs = tick => {
            if ((division & 0x8000) != 0) { int fps = 256 - ((division >> 8) & 0xFF); int tpf = division & 0xFF; return tick * 1000.0 / (fps * Math.Max(1, tpf)); }
            double ms = 0; long prev = 0; double us = 500000;
            foreach (long[] tp in tempos) { if (tp[0] >= tick) break; ms += (tp[0] - prev) * us / division / 1000.0; prev = tp[0]; us = tp[1]; }
            return ms + (tick - prev) * us / division / 1000.0;
        };
        lengthMs = toMs(lastTick);
        Line cur = null;
        foreach (Ev e in PickLyrics(texts)) {
            string s = e.Text; double t = toMs(e.Tick);
            bool breakBefore = false;
            if (s.StartsWith("\\")) { breakBefore = true; s = s.Substring(1); }
            else if (s.StartsWith("/")) { breakBefore = true; s = s.Substring(1); }
            if (s.StartsWith("\r") || s.StartsWith("\n")) { breakBefore = true; s = s.TrimStart('\r', '\n'); }
            bool breakAfter = s.EndsWith("\r") || s.EndsWith("\n");
            s = s.TrimEnd('\r', '\n').Replace("\r", " ").Replace("\n", " ");
            if (breakBefore && cur != null) { lines.Add(cur); cur = null; }
            if (s.Length > 0) {
                if (cur == null) cur = new Line { Start = t, Timed = true };
                cur.Words.Add(new Word { T = t, Text = s });
            }
            if (breakAfter && cur != null) { lines.Add(cur); cur = null; }
        }
        if (cur != null) lines.Add(cur);
        lines = lines.Where(l => l.Text.Length > 0).ToList();
        for (int i = 0; i < lines.Count; i++) {
            lines[i].End = i + 1 < lines.Count ? lines[i + 1].Start : Math.Max(lines[i].Start + 4000, Math.Min(lengthMs, lines[i].Words.Last().T + 6000));
            Finish(lines[i]);
        }
        return lines;
    }
}

/// <summary>Draws CD+G graphics (the karaoke pictures and words on CD+G discs and MP3+G files): 300 packets a second, 300x216 pixels, 16 colours.</summary>
public class Cdg {
    public const int W = 300, H = 216;
    readonly byte[] data;
    readonly byte[] pix = new byte[W * H];
    readonly int[] pal = new int[16];
    public readonly int[] Frame = new int[W * H];
    int border, hOff, vOff; long packet; bool dirty;
    public Cdg(byte[] d) { data = d; Reset(); }
    public long Packets { get { return data.Length / 24; } }
    public void Reset() { Array.Clear(pix, 0, pix.Length); for (int i = 0; i < 16; i++) pal[i] = unchecked((int)0xFF000000); border = 0; hOff = vOff = 0; packet = 0; dirty = true; }

    /// <summary>Plays the packets up to the given time. True if the picture changed.</summary>
    public bool AdvanceTo(double ms) {
        long target = (long)(Math.Max(0, ms) * 0.3);
        if (target < packet) Reset();
        if (target > Packets) target = Packets;
        while (packet < target) { Do((int)(packet * 24)); packet++; }
        if (!dirty) return false;
        Compose(); dirty = false; return true;
    }

    void Do(int o) {
        if ((data[o] & 0x3F) != 9) return;
        int ins = data[o + 1] & 0x3F; int d = o + 4;
        switch (ins) {
            case 1: { int c = data[d] & 0x0F; { for (int i = 0; i < pix.Length; i++) pix[i] = (byte)c; border = c; dirty = true; } break; }
            case 2: border = data[d] & 0x0F; dirty = true; break;
            case 6: case 38: Tile(d, ins == 38); break;
            case 20: case 24: Scroll(d, ins == 24); break;
            case 30: case 31: {
                int baseI = ins == 30 ? 0 : 8;
                for (int i = 0; i < 8; i++) {
                    int hi = data[d + 2 * i] & 0x3F, lo = data[d + 2 * i + 1] & 0x3F;
                    int r = (hi & 0x3C) >> 2, g = ((hi & 0x03) << 2) | ((lo & 0x30) >> 4), b = lo & 0x0F;
                    pal[baseI + i] = unchecked((int)0xFF000000) | (r * 17 << 16) | (g * 17 << 8) | (b * 17);
                }
                dirty = true; break;
            }
        }
    }

    void Tile(int d, bool xor) {
        int c0 = data[d] & 0x0F, c1 = data[d + 1] & 0x0F;
        int row = data[d + 2] & 0x1F, col = data[d + 3] & 0x3F;
        int x0 = col * 6, y0 = row * 12;
        if (x0 + 6 > W || y0 + 12 > H) return;
        for (int y = 0; y < 12; y++) {
            int bits = data[d + 4 + y] & 0x3F; int p = (y0 + y) * W + x0;
            for (int x = 0; x < 6; x++) {
                int on = (bits >> (5 - x)) & 1; int c = on == 1 ? c1 : c0;
                pix[p + x] = xor ? (byte)((pix[p + x] ^ c) & 0x0F) : (byte)c;
            }
        }
        dirty = true;
    }

    void Scroll(int d, bool copy) {
        int color = data[d] & 0x0F, hs = data[d + 1] & 0x3F, vs = data[d + 2] & 0x3F;
        int hCmd = (hs & 0x30) >> 4, vCmd = (vs & 0x30) >> 4;
        hOff = Math.Min(hs & 0x07, 5); vOff = Math.Min(vs & 0x0F, 11);
        int dx = hCmd == 1 ? 6 : hCmd == 2 ? -6 : 0, dy = vCmd == 1 ? 12 : vCmd == 2 ? -12 : 0;
        if (dx != 0 || dy != 0) {
            byte[] old = (byte[])pix.Clone();
            for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
                int sx = x - dx, sy = y - dy;
                if (copy) { sx = (sx + W) % W; sy = (sy + H) % H; pix[y * W + x] = old[sy * W + sx]; }
                else pix[y * W + x] = (sx < 0 || sx >= W || sy < 0 || sy >= H) ? (byte)color : old[sy * W + sx];
            }
        }
        dirty = true;
    }

    void Compose() {
        int bc = pal[border];
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
            int i = y * W + x;
            if (x < 6 || x >= 294 || y < 12 || y >= 204) { Frame[i] = bc; continue; }
            int sx = (x + hOff) % W, sy = (y + vOff) % H;
            Frame[i] = pal[pix[sy * W + sx]];
        }
    }
}

/// <summary>Plays MIDI karaoke files through Windows' own MIDI player (MCI sequencer).</summary>
public static class Midi {
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern int mciSendString(string cmd, StringBuilder ret, int len, IntPtr cb);
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern bool mciGetErrorString(int err, StringBuilder buf, int len);
    [DllImport("winmm.dll")] static extern int midiOutSetVolume(IntPtr h, uint vol);
    [DllImport("winmm.dll")] static extern int midiOutGetNumDevs();
    static bool open;
    public static string LastError = "";
    static string Send(string cmd) {
        StringBuilder sb = new StringBuilder(256);
        int r = mciSendString(cmd, sb, sb.Capacity, IntPtr.Zero);
        if (r != 0) { StringBuilder e = new StringBuilder(256); mciGetErrorString(r, e, e.Capacity); LastError = e.ToString(); throw new InvalidOperationException(LastError); }
        return sb.ToString();
    }
    public static double Open(string path) {
        Close();
        Send("open \"" + path + "\" type sequencer alias kpmidi");
        open = true;
        Send("set kpmidi time format milliseconds");
        double len; double.TryParse(Send("status kpmidi length"), NumberStyles.Any, CultureInfo.InvariantCulture, out len);
        return len;
    }
    public static void Play(double fromMs) { if (open) Send("play kpmidi from " + ((long)Math.Max(0, fromMs)).ToString(CultureInfo.InvariantCulture)); }
    public static void Pause() { if (open) { try { Send("pause kpmidi"); } catch { /* already stopped */ } } }
    public static double Position { get { if (!open) return 0; double p; double.TryParse(Send("status kpmidi position"), NumberStyles.Any, CultureInfo.InvariantCulture, out p); return p; } }
    public static string Mode { get { return open ? Send("status kpmidi mode") : "closed"; } }
    public static void Close() { if (open) { try { Send("close kpmidi"); } catch { /* already closed */ } open = false; } }
    public static void SetVolume(double v) {
        uint lv = (uint)(Math.Max(0, Math.Min(1, v)) * 0xFFFF);
        uint both = lv | (lv << 16);
        try { int n = midiOutGetNumDevs(); for (int i = 0; i < n; i++) midiOutSetVolume((IntPtr)i, both); midiOutSetVolume((IntPtr)(-1), both); } catch { /* no MIDI device: volume stays as it is */ }
    }
}
}
'@)
}
#endregion CORE

#region LIBRARY
# ---------------------------------------------------------------------------
#  The songs: remembered list, background search of the folders, favourites
#  and how often each was sung, the queue
# ---------------------------------------------------------------------------
$script:Songs = New-Object 'System.Collections.ObjectModel.ObservableCollection[KpCore.Song]'
$script:ByKey = @{}
$script:Known = @{}    # song key -> @{ Fav; Plays; Last }
$script:Queue = New-Object 'System.Collections.ObjectModel.ObservableCollection[KpCore.QueueItem]'
$script:Tab = ''       # '', 'Fav', 'Recent' or 'Sing'
$script:Scan = $null
$script:Fetch = $null     # Get words, while it runs
$script:ScanNote = $null  # what Get words found, shown after the list is read again

function Read-Known {
    $script:Known = @{}
    if (-not (Test-Path -LiteralPath $script:KnownPath)) { return }
    try {
        $j = Get-Content -LiteralPath $script:KnownPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $j.PSObject.Properties) { $script:Known[$p.Name] = @{ Fav = [bool]$p.Value.Fav; Plays = [int]$p.Value.Plays; Last = [string]$p.Value.Last; Shift = [int]$p.Value.Shift } }
    } catch { Write-AppLog "songs.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Known {
    <# Writes favourites and plays; with -Song, that song's entry is brought up to date first. #>
    param([KpCore.Song]$Song)
    if ($Song) {
        $shift = if ($script:Known.ContainsKey($Song.Key)) { [int]$script:Known[$Song.Key].Shift } else { 0 }
        if ($Song.Favourite -or $Song.Plays -gt 0 -or $shift) { $script:Known[$Song.Key] = @{ Fav = $Song.Favourite; Plays = $Song.Plays; Last = $Song.LastSung; Shift = $shift } }
        elseif ($script:Known.ContainsKey($Song.Key)) { $script:Known.Remove($Song.Key) }
    }
    $o = [ordered]@{}
    foreach ($k in ($script:Known.Keys | Sort-Object)) { $o[$k] = [pscustomobject]$script:Known[$k] }
    try { ConvertTo-Json -InputObject ([pscustomobject]$o) -Depth 4 | Set-Content -LiteralPath $script:KnownPath -Encoding UTF8 }
    catch { Write-AppLog "songs.json couldn't be saved: $($_.Exception.Message)" }
}

function Read-Library {
    <# The list from last time, so it's there at once while the folders are read again. #>
    $list = New-Object 'System.Collections.Generic.List[KpCore.Song]'
    try { $list = [KpCore.Store]::LoadLibrary($script:LibraryPath) } catch { Write-AppLog "library.json couldn't be read: $($_.Exception.Message)" }
    Set-Library $list
}

function Save-Library {
    try { [KpCore.Store]::SaveLibrary($script:LibraryPath, $script:Songs) }
    catch { Write-AppLog "library.json couldn't be saved: $($_.Exception.Message)" }
}

function Set-Library($List) {
    <# Replaces the song list (keeping favourites, plays and the queue). #>
    $script:ByKey = @{}
    foreach ($s in $List) {
        $k = $script:Known[$s.Key]
        if ($k) { $s.Favourite = $k.Fav; $s.Plays = $k.Plays; $s.LastSung = $k.Last }
        $script:ByKey[$s.Key] = $s
    }
    $script:Songs = New-Object 'System.Collections.ObjectModel.ObservableCollection[KpCore.Song]' (, [System.Collections.Generic.List[KpCore.Song]]$List)
    $ui = $script:UI
    if ($ui) {
        $sel = $ui.LstSongs.SelectedItem
        $ui.LstSongs.ItemsSource = $script:Songs
        if ($sel -and $script:ByKey[$sel.Key]) { $ui.LstSongs.SelectedItem = $script:ByKey[$sel.Key] }
    }
    # Queue entries point at the new song objects
    foreach ($q in @($script:Queue)) { if ($q.Song -and $script:ByKey[$q.Song.Key]) { $q.Song = $script:ByKey[$q.Song.Key] } }
    if ($ui) { $ui.TxtSummary.Text = [KpCore.Store]::Summary($script:Songs) }
    Show-Songs
}

function Start-Scan {
    if ($script:Scan -or $script:Fetch) { return }
    $folders = @($script:Settings.Folders | Where-Object { $_ })
    if (-not $folders.Count) { Show-Songs; return }
    $script:Scan = New-Object KpCore.Scanner ($script:Settings.TitleFirst -eq 'True'), $script:Songs
    $script:Scan.Start([string[]]$folders)
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkLabel.Text = 'Looking for songs...'
    $script:ScanTimer.Start()
}

function Update-Scan {
    $sc = $script:Scan
    if (-not $sc) { $script:ScanTimer.Stop(); return }
    $ui = $script:UI
    $ui.WorkLabel.Text = 'Looking for songs: {0:N0} found in {1:N0} folders' -f $sc.Found, $sc.Folders
    $ui.WorkLabel.ToolTip = $sc.Current
    if (-not $sc.Done) { return }
    $script:ScanTimer.Stop(); $script:Scan = $null
    $ui.WorkPanel.Visibility = 'Collapsed'
    if ($sc.Stop) { $script:ScanNote = $null; Set-Status 'Stopped looking: the list is as it was.'; return }
    $missing = @($script:Settings.Folders | Where-Object { $_ -and -not (Test-Path -LiteralPath $_) })
    $list = New-Object 'System.Collections.Generic.List[KpCore.Song]'
    foreach ($s in $sc.Songs) { $list.Add($s) }
    # Songs in a folder that can't be reached now (a NAS that's off) stay in the list
    if ($missing.Count) { foreach ($s in $script:Songs) { foreach ($m in $missing) { if ($s.FilePath.StartsWith($m, [StringComparison]::OrdinalIgnoreCase)) { $list.Add($s); break } } } }
    Set-Library $list
    Save-Library
    $msg = 'Found {0:N0} songs.' -f $list.Count
    $warn = $false
    if ($script:ScanNote) { $msg = $script:ScanNote.Text; $warn = $script:ScanNote.Warn; $script:ScanNote = $null }
    if ($missing.Count) { $msg += " Couldn't reach: $($missing -join ', ') (its songs from last time are still listed)." }
    if ($sc.Error) { $msg += " Problem: $($sc.Error)" }
    Set-Status $msg $(if ($missing.Count -or $sc.Error -or $warn) { 'Warn' } else { 'Soft' })
    Show-Folders
}

function Read-Queue {
    $script:Queue.Clear()
    if (-not (Test-Path -LiteralPath $script:QueuePath)) { return }
    try {
        # Windows PowerShell 5.1 hands a JSON array down the pipe as ONE item, so
        # @(... | ConvertFrom-Json) would hold a single array and every singer
        # after the first was lost. Keep it in a variable first, then go through it.
        $rows = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $script:QueuePath -Raw -Encoding UTF8)
        foreach ($r in @($rows)) {
            $s = $script:ByKey[[string]$r.Key]
            if ($s) { $q = New-Object KpCore.QueueItem; $q.Singer = [string]$r.Singer; $q.Song = $s; $script:Queue.Add($q) }
        }
    } catch { Write-AppLog "queue.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Queue {
    $rows = foreach ($q in $script:Queue) { [pscustomobject]@{ Singer = $q.Singer; Key = $q.Song.Key } }
    try { ConvertTo-Json -InputObject @($rows) -Depth 3 | Set-Content -LiteralPath $script:QueuePath -Encoding UTF8 }
    catch { Write-AppLog "queue.json couldn't be saved: $($_.Exception.Message)" }
    Show-QueueState
}
#endregion LIBRARY

#region STAGE
# ---------------------------------------------------------------------------
#  The stage: where the words, CD+G pictures or video show. One in the main
#  window, and one more on the sing screen when it's open; both show the same.
# ---------------------------------------------------------------------------
$script:StageXaml = @'
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ClipToBounds="True">
  <Grid.Background>
    <RadialGradientBrush GradientOrigin="0.5,0.25" Center="0.5,0.4" RadiusX="0.85" RadiusY="0.95">
      <GradientStop Color="#3A2418" Offset="0"/><GradientStop Color="#0B0806" Offset="1"/>
    </RadialGradientBrush>
  </Grid.Background>
  <Rectangle x:Name="SVideo" Visibility="Collapsed"/>
  <Image x:Name="SCdg" Stretch="Uniform" RenderOptions.BitmapScalingMode="NearestNeighbor" Visibility="Collapsed"/>
  <Viewbox Stretch="Uniform">
    <Grid Width="1280" Height="720">
      <StackPanel x:Name="SLyrics" VerticalAlignment="Center" Margin="60,0" Visibility="Collapsed">
        <Viewbox StretchDirection="DownOnly" Height="62"><TextBlock x:Name="SPrev" FontFamily="Segoe UI" FontSize="40" Foreground="#8A796C"/></Viewbox>
        <TextBlock x:Name="SDots" FontFamily="Segoe UI Symbol" FontSize="34" Foreground="#FFE14D" HorizontalAlignment="Center" Height="58" Margin="0,8,0,0"/>
        <Viewbox StretchDirection="DownOnly" Height="112"><TextBlock x:Name="SCur" FontFamily="Segoe UI" FontSize="76" FontWeight="SemiBold" Foreground="White"/></Viewbox>
        <Viewbox StretchDirection="DownOnly" Height="84" Margin="0,14,0,0"><TextBlock x:Name="SNext1" FontFamily="Segoe UI" FontSize="56" Foreground="#F5EEE8"/></Viewbox>
        <Viewbox StretchDirection="DownOnly" Height="72" Margin="0,6,0,0"><TextBlock x:Name="SNext2" FontFamily="Segoe UI" FontSize="48" Foreground="#B8A99C"/></Viewbox>
      </StackPanel>
      <StackPanel x:Name="SCard" VerticalAlignment="Center" HorizontalAlignment="Center" Margin="80,0">
        <TextBlock x:Name="SCardTop" FontFamily="Segoe UI" FontSize="36" FontWeight="SemiBold" Foreground="#FFE14D" HorizontalAlignment="Center"/>
        <Viewbox StretchDirection="DownOnly" MaxWidth="1100" MaxHeight="130" Margin="0,6,0,0"><TextBlock x:Name="SCardTitle" FontFamily="Segoe UI" FontSize="88" FontWeight="SemiBold" Foreground="White"/></Viewbox>
        <Viewbox StretchDirection="DownOnly" MaxWidth="1100" MaxHeight="70" Margin="0,8,0,0"><TextBlock x:Name="SCardArtist" FontFamily="Segoe UI" FontSize="44" Foreground="#D9CCC1"/></Viewbox>
        <TextBlock x:Name="SCardBottom" FontFamily="Segoe UI" FontSize="30" Foreground="#B8A99C" HorizontalAlignment="Center" Margin="0,40,0,0"/>
      </StackPanel>
      <Border x:Name="SBanner" VerticalAlignment="Top" HorizontalAlignment="Center" Margin="0,26,0,0" CornerRadius="26" Background="#C0281A10" Padding="28,10" Visibility="Collapsed">
        <TextBlock x:Name="SBannerText" FontFamily="Segoe UI" FontSize="30" FontWeight="SemiBold" Foreground="White"/>
      </Border>
    </Grid>
  </Viewbox>
</Grid>
'@
$script:Stages = New-Object System.Collections.ArrayList
$script:Sung = [Windows.Media.Color]::FromRgb(0xFF, 0xE1, 0x4D)
$script:Unsung = [Windows.Media.Colors]::White
$script:WipeFont = New-Object Windows.Media.Typeface ((New-Object Windows.Media.FontFamily 'Segoe UI'), [Windows.FontStyles]::Normal, [Windows.FontWeights]::SemiBold, [Windows.FontStretches]::Normal)
$script:CdgBitmap = New-Object Windows.Media.Imaging.WriteableBitmap 300, 216, 96, 96, ([Windows.Media.PixelFormats]::Bgr32), $null
$script:CdgRect = New-Object Windows.Int32Rect 0, 0, 300, 216

function New-Stage {
    <# Makes a stage and puts it in the given Border/Grid; returns its parts. #>
    param([Windows.Controls.Decorator]$Holder)
    $root = [Windows.Markup.XamlReader]::Parse($script:StageXaml)
    $st = @{ Root = $root }
    foreach ($n in 'SVideo', 'SCdg', 'SLyrics', 'SPrev', 'SDots', 'SCur', 'SNext1', 'SNext2', 'SCard', 'SCardTop', 'SCardTitle', 'SCardArtist', 'SCardBottom', 'SBanner', 'SBannerText') { $st[$n] = $root.FindName($n) }
    $st.SCdg.Source = $script:CdgBitmap
    $st.SVideo.Fill = $script:VideoBrush
    $wipe = New-Object Windows.Media.LinearGradientBrush
    $wipe.StartPoint = '0,0'; $wipe.EndPoint = '1,0'
    foreach ($o in 0, 0, 0, 1) { [void]$wipe.GradientStops.Add((New-Object Windows.Media.GradientStop $script:Sung, $o)) }
    $wipe.GradientStops[2].Color = $script:Unsung; $wipe.GradientStops[3].Color = $script:Unsung
    $st.SCur.Foreground = $wipe
    $st.Wipe = $wipe
    $Holder.Child = $root
    [void]$script:Stages.Add($st)
    Show-StageState
    return $st
}

function Set-StageText([string]$Name, [string]$Text) { foreach ($st in $script:Stages) { $st[$Name].Text = $Text } }
function Set-StageShown([string]$Name, [bool]$Shown) { foreach ($st in $script:Stages) { $st[$Name].Visibility = $(if ($Shown) { 'Visible' } else { 'Collapsed' }) } }
function Set-Wipe([double]$Offset) {
    foreach ($st in $script:Stages) { $g = $st.Wipe.GradientStops; $g[1].Offset = $Offset; $g[2].Offset = $Offset }
}

function Show-Card([string]$Top, [string]$Title, [string]$Artist, [string]$Bottom) {
    Set-StageText 'SCardTop' $Top; Set-StageText 'SCardTitle' $Title; Set-StageText 'SCardArtist' $Artist; Set-StageText 'SCardBottom' $Bottom
    Set-StageShown 'SCard' $true; Set-StageShown 'SLyrics' $false
}

function Show-StageState {
    <# Puts every stage in step with what's playing (used when a stage is made or a song starts or ends). #>
    $n = $script:Now
    if (-not $n) {
        Set-StageShown 'SVideo' $false; Set-StageShown 'SCdg' $false; Set-StageShown 'SLyrics' $false; Set-StageShown 'SBanner' $false
        if ($script:NextUp) { Show-NextUp } else { Show-Card '' 'Karaoke Sing-Along' 'Pick a song, then Sing now' $script:IdleNote }
        return
    }
    Set-StageShown 'SVideo' ($n.Kind -eq 'Video'); Set-StageShown 'SCdg' ($n.Kind -eq 'CD+G')
    if ($n.Kind -in 'CD+G', 'Video') { Set-StageShown 'SCard' $false; Set-StageShown 'SLyrics' $false }
    $n.Shown = -99   # redraw the words on the next tick
}

function Show-NextUp {
    $q = $script:Queue | Select-Object -First 1
    if (-not $q) { $script:NextUp = $false; Show-StageState; return }
    $bottom = if ($script:AutoAt) { 'Starting in {0}' -f [Math]::Max(1, [int][Math]::Ceiling(($script:AutoAt - (Get-Date)).TotalSeconds)) } else { 'Press Play when you''re ready' }
    $what = $q.Song.Title + $(if ($q.Song.Artist) { "  ·  $($q.Song.Artist)" } else { '' })
    Show-Card 'Next up' $(if ($q.Singer) { $q.Singer } else { $q.Song.Title }) $(if ($q.Singer) { $what } else { $q.Song.Artist }) $bottom
}

function Update-Words([double]$T) {
    <# Shows the lines around time T and how much of the current line has been sung. #>
    $n = $script:Now
    $lines = $n.Lines
    if (-not $lines -or $lines.Count -eq 0) {
        if ($n.Shown -ne -50) { Show-Card $n.Who $n.Song.Title $n.Song.Artist 'No words found in this file'; $n.Shown = -50 }
        return
    }
    $first = $lines[0]
    if ($T -lt $first.Start - 4000 -and $first.Start -gt 6000) {
        if ($n.Shown -ne -10) { Show-Card $n.Who $n.Song.Title $n.Song.Artist $(if ($n.Kind -eq 'Sing-along') { 'Sing along with the original' } else { $n.Song.Badge }); $n.Shown = -10 }
        return
    }
    # The line being sung (or the last one sung)
    $i = [Math]::Max(-1, [Math]::Min($n.Index, $lines.Count - 1))
    while ($i -ge 0 -and $lines[$i].Start -gt $T) { $i-- }
    while ($i + 1 -lt $lines.Count -and $lines[$i + 1].Start -le $T) { $i++ }
    $n.Index = $i
    $wipe = 0.0; $target = $null; $gapFrom = 0
    if ($i -lt 0) { $show = 0; $target = $first.Start; $gapFrom = 0 }
    elseif ($T -gt $lines[$i].SungEnd + 1200 -and $i + 1 -lt $lines.Count) { $show = $i + 1; $target = $lines[$i + 1].Start; $gapFrom = $lines[$i].SungEnd }
    elseif ($T -gt $lines[$i].SungEnd) { $show = $i; $wipe = 1.0 }
    else { $show = $i; $wipe = $lines[$i].Wipe($T, $script:WipeFont, 76) }
    if ($n.Shown -ne $show) {
        Set-StageShown 'SCard' $false; Set-StageShown 'SLyrics' $true
        Set-StageText 'SPrev' $(if ($show -gt 0) { $lines[$show - 1].Text } else { '' })
        Set-StageText 'SCur' $lines[$show].Text
        Set-StageText 'SNext1' $(if ($show + 1 -lt $lines.Count) { $lines[$show + 1].Text } else { '' })
        Set-StageText 'SNext2' $(if ($show + 2 -lt $lines.Count) { $lines[$show + 2].Text } else { '' })
        $n.Shown = $show
    }
    Set-Wipe $wipe
    # Count-in dots before the singing starts again after a break
    $dots = ''
    if ($null -ne $target) {
        $left = $target - $T
        if ($left -gt 0 -and $left -le 3200 -and ($target - $gapFrom) -gt 4500) { $dots = (@('●') * [int][Math]::Ceiling($left / 1000.0)) -join '   ' }
    }
    if ($n.Dots -ne $dots) { Set-StageText 'SDots' $dots; $n.Dots = $dots }
}
#endregion STAGE

#region PLAYER
# ---------------------------------------------------------------------------
#  Playing: music and video through Windows' media player, MIDI through
#  Windows' MIDI player, a 30-times-a-second tick that keeps the words in step
# ---------------------------------------------------------------------------
$script:Media = New-Object Windows.Media.MediaPlayer
$script:VideoDrawing = New-Object Windows.Media.VideoDrawing
$script:VideoDrawing.Player = $script:Media
$script:VideoDrawing.Rect = New-Object Windows.Rect 0, 0, 16, 9
$script:VideoBrush = New-Object Windows.Media.DrawingBrush $script:VideoDrawing
$script:VideoBrush.Stretch = 'Uniform'
$script:Now = $null        # what's playing
$script:NextUp = $false    # showing "Next up" between songs
$script:AutoAt = $null     # when the next song starts by itself
$script:IdleNote = ''

function Get-SongFiles([KpCore.Song]$Song) {
    <# The song's files to play: unpacked from its zip into the temp folder if need be. #>
    if (-not $Song.Zip) { return @{ Media = $Song.Media; Words = $Song.Words } }
    if (-not (Test-Path -LiteralPath $Song.Zip)) { throw "The zip isn't there any more: $($Song.Zip)" }
    $dir = Join-Path $script:TempDir ('zip-' + [DateTime]::Now.Ticks)
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $za = [IO.Compression.ZipFile]::OpenRead($Song.Zip)
    try {
        $out = @{}
        foreach ($pair in @(@('Media', $Song.Media), @('Words', $Song.Words))) {
            if (-not $pair[1]) { continue }
            $e = $za.GetEntry($pair[1]); if (-not $e) { throw "$($pair[1]) isn't in the zip any more." }
            $dest = Join-Path $dir ([IO.Path]::GetFileName($pair[1]))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest, $true)
            $out[$pair[0]] = $dest
        }
        return $out
    } finally { $za.Dispose() }
}

function Clear-TempFiles {
    if (-not (Test-Path -LiteralPath $script:TempDir)) { return }
    foreach ($d in @(Get-ChildItem -LiteralPath $script:TempDir -Force -ErrorAction SilentlyContinue)) {
        try { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop } catch { Write-Verbose "in use: $($d.FullName)" }
    }
}

function Start-Song {
    param([KpCore.Song]$Song, [string]$Singer = '')
    if (-not $Song) { Set-Status 'Pick a song first.' 'Warn'; return }
    Stop-Song -Quiet
    $script:NextUp = $false; $script:AutoAt = $null
    $f = Get-SongFiles $Song
    foreach ($p in @($f.Media, $f.Words)) { if ($p -and -not (Test-Path -LiteralPath $p)) { throw "This file isn't there any more:`n$p`n`nLook again reads the folders again." } }
    $n = @{ Song = $Song; Singer = $Singer; Kind = $Song.Kind; Lines = $null; Cdg = $null; Length = 0.0; Paused = $false; PausedAt = 0.0
            Index = -1; Shown = -99; Dots = $null; Counted = $false; Started = Get-Date; Banner = $true; MidiSeen = $false
            Who = $(if ($Singer) { "$Singer is singing" } else { '' })
            Shift = $(if ($script:Known.ContainsKey($Song.Key)) { [double]$script:Known[$Song.Key].Shift } else { 0.0 }) }
    switch ($Song.Kind) {
        'MIDI' {
            if (-not (Test-Path -LiteralPath $script:TempDir)) { New-Item -ItemType Directory -Path $script:TempDir -Force | Out-Null }
            # Windows' MIDI player only opens .mid files, and not every path: play a copy
            $copy = Join-Path $script:TempDir ('play-' + [DateTime]::Now.Ticks + '.mid')
            Copy-Item -LiteralPath $f.Media -Destination $copy -Force
            $t = ''; $a = ''; $len = 0.0
            $n.Lines = [KpCore.Lyrics]::ReadMidi($f.Media, [ref]$t, [ref]$a, [ref]$len)
            try { $n.Length = [KpCore.Midi]::Open($copy) } catch { $why = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }; throw "Windows couldn't play this MIDI file: $why" }
            if ($n.Length -le 0) { $n.Length = $len }
            [KpCore.Midi]::SetVolume([double]$script:Settings.Volume / 100)
            [KpCore.Midi]::Play(0)
            $n.Ready = $true
        }
        default {
            if ($Song.Kind -in 'Lyrics', 'Sing-along') { $n.Lines = [KpCore.Lyrics]::ReadLrc($f.Words) }
            if ($Song.Kind -eq 'CD+G') {
                $n.Cdg = New-Object KpCore.Cdg (, [IO.File]::ReadAllBytes($f.Words))
                [void]$n.Cdg.AdvanceTo(0); $script:CdgBitmap.WritePixels($script:CdgRect, $n.Cdg.Frame, 1200, 0)
            }
            $n.Ready = $false
            $script:Media.Volume = [double]$script:Settings.Volume / 100
            $script:Media.Open([Uri]$f.Media)
            $script:Media.Play()
        }
    }
    $script:Now = $n
    Show-StageState
    if ($n.Kind -in 'CD+G', 'Video' -and $Singer) { Set-StageText 'SBannerText' "$Singer is singing"; Set-StageShown 'SBanner' $true }
    $script:Tick.Start()
    Show-NowPlaying
    Set-Status "Playing $($Song.Title)$(if ($Song.Artist) { " by $($Song.Artist)" })$(if ($Singer) { ", sung by $Singer" })."
    Write-AppLog "Play $($Song.Kind): $($Song.FilePath)"
}

function Stop-Song {
    param([switch]$Quiet)
    try { $script:Media.Stop(); $script:Media.Close() } catch { Write-Verbose 'media close' }
    [KpCore.Midi]::Close()
    $was = $script:Now
    $script:Now = $null
    Set-StageShown 'SBanner' $false
    if (-not $Quiet) {
        $script:IdleNote = ''
        $script:NextUp = [bool]$script:Queue.Count
        Show-StageState; Show-NowPlaying
        if ($was) { Set-Status "Stopped $($was.Song.Title)." }
    }
}

function Get-Position {
    $n = $script:Now
    if (-not $n) { return 0.0 }
    if ($n.Kind -eq 'MIDI') { if ($n.Paused) { return $n.PausedAt }; return [KpCore.Midi]::Position }
    return $script:Media.Position.TotalMilliseconds
}

function Switch-Pause {
    $n = $script:Now
    if (-not $n) { return }
    if ($n.Paused) {
        $n.Paused = $false
        if ($n.Kind -eq 'MIDI') { [KpCore.Midi]::Play($n.PausedAt) } else { $script:Media.Play() }
    } else {
        $n.PausedAt = Get-Position; $n.Paused = $true
        if ($n.Kind -eq 'MIDI') { [KpCore.Midi]::Pause() } else { $script:Media.Pause() }
    }
    Show-NowPlaying
}

function Move-Position([double]$Ms) {
    <# Jumps to a time in the song (milliseconds). #>
    $n = $script:Now
    if (-not $n) { return }
    $len = if ($n.Length -gt 0) { $n.Length } else { [double]::MaxValue }
    $Ms = [Math]::Max(0, [Math]::Min($Ms, $len - 400))
    if ($n.Kind -eq 'MIDI') {
        if ($n.Paused) { $n.PausedAt = $Ms } else { [KpCore.Midi]::Play($Ms) }
    } else { $script:Media.Position = [TimeSpan]::FromMilliseconds($Ms) }
    $n.Index = -1; $n.Shown = -99
    Update-Playing
}

function Complete-Song {
    <# A song has played to its end: count it, then show who's next. #>
    $n = $script:Now
    if (-not $n) { return }
    if (-not $n.Counted) { Add-Play $n.Song }
    Stop-Song -Quiet
    $script:IdleNote = "That was $($n.Song.Title)"
    if ($script:Queue.Count) {
        $script:NextUp = $true
        if ($script:Settings.AutoNext -eq 'True') { $script:AutoAt = (Get-Date).AddSeconds(10); $script:Tick.Start() }
    }
    Show-StageState; Show-NowPlaying
    Set-Status $(if ($script:Queue.Count) { "Finished $($n.Song.Title). Next up: $($script:Queue[0].Singer)" } else { "Finished $($n.Song.Title)." })
}

function Add-Play([KpCore.Song]$Song) {
    $Song.Plays++
    $Song.LastSung = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
    if ($script:Now -and $script:Now.Song -eq $Song) { $script:Now.Counted = $true }
    Save-Known $Song
    Update-Tabs
}

function Update-Playing {
    <# The tick: keeps the words, CD+G picture, time and bar in step. #>
    if ($script:AutoAt) {
        if ((Get-Date) -ge $script:AutoAt) { $script:AutoAt = $null; Start-NextInQueue; return }
        Show-NextUp; return
    }
    $n = $script:Now
    if (-not $n) { $script:Tick.Stop(); return }
    if ($n.Kind -eq 'MIDI' -and -not $n.Paused) {
        $mode = [KpCore.Midi]::Mode
        if ($mode -eq 'playing') { $n.MidiSeen = $true }
        elseif ($n.MidiSeen -and $mode -eq 'stopped') { Complete-Song; return }
    }
    $t = Get-Position
    if ($n.Kind -ne 'MIDI' -and $script:Media.NaturalDuration.HasTimeSpan) { $n.Length = $script:Media.NaturalDuration.TimeSpan.TotalMilliseconds }
    switch ($n.Kind) {
        'CD+G' { if ($n.Cdg.AdvanceTo($t)) { $script:CdgBitmap.WritePixels($script:CdgRect, $n.Cdg.Frame, 1200, 0) } }
        'Video' { }
        default { Update-Words ($t + $n.Shift) }
    }
    if ($n.Banner -and ((Get-Date) - $n.Started).TotalSeconds -gt 7) { $n.Banner = $false; Set-StageShown 'SBanner' $false }
    if (-not $n.Counted -and $n.Length -gt 0 -and $t -ge [Math]::Min(30000, $n.Length * 0.5)) { Add-Play $n.Song }
    # Time and bar, a few times a second is enough
    $ui = $script:UI
    if (-not $script:Dragging) {
        $script:SettingBar = $true
        $ui.SldSeek.Maximum = [Math]::Max(1, $n.Length / 1000); $ui.SldSeek.Value = [Math]::Min($ui.SldSeek.Maximum, $t / 1000)
        $script:SettingBar = $false
    }
    $ui.TxtTime.Text = '{0} / {1}' -f (Format-Time $t), (Format-Time $n.Length)
}

function Move-Words([int]$By) {
    <# Words sooner (+) or later (-) for the song that's playing, in milliseconds; remembered for that song. #>
    $n = $script:Now
    if (-not $n -or $n.Kind -in 'CD+G', 'Video') { Show-WordsShift; return }
    $n.Shift = [Math]::Max(-5000, [Math]::Min(5000, $n.Shift + $By))
    $k = $n.Song.Key
    if (-not $script:Known.ContainsKey($k)) { $script:Known[$k] = @{ Fav = $n.Song.Favourite; Plays = $n.Song.Plays; Last = $n.Song.LastSung; Shift = 0 } }
    $script:Known[$k].Shift = [int]$n.Shift
    Save-Known -Song $n.Song
    Show-WordsShift
}

function Show-WordsShift {
    $n = $script:Now
    if (-not $n) { Set-Status 'Start a song first, then move its words sooner or later.'; return }
    if ($n.Kind -in 'CD+G', 'Video') { Set-Status "The words of $($n.Kind) songs are part of the picture, so they can't be moved." 'Warn'; return }
    if ($n.Shift -eq 0) { Set-Status 'Words back in their own timing for this song.'; return }
    Set-Status ('Words {0:0.0} s {1} for this song (remembered for next time).' -f ([Math]::Abs($n.Shift) / 1000), $(if ($n.Shift -gt 0) { 'sooner' } else { 'later' }))
}

function Format-Time([double]$Ms) {
    if ($Ms -le 0 -or [double]::IsNaN($Ms)) { return '0:00' }
    $s = [int][Math]::Floor($Ms / 1000)
    return '{0}:{1:00}' -f [int][Math]::Floor($s / 60), ($s % 60)
}

function Show-NowPlaying {
    $ui = $script:UI
    if (-not $ui) { return }
    $n = $script:Now
    if ($n) {
        $ui.TxtNowTitle.Text = $n.Song.Title + $(if ($n.Song.Artist) { "  ·  $($n.Song.Artist)" } else { '' })
        $ui.TxtNowSinger.Text = $(if ($n.Singer) { "Sung by $($n.Singer)  ·  " } else { '' }) + $n.Song.Badge
        $ui.TxtPlayIcon.Text = $(if ($n.Paused) { [char]0xE768 } else { [char]0xE769 })
        $ui.TxtPlayWord.Text = $(if ($n.Paused) { 'Play' } else { 'Pause' })
    } else {
        $ui.TxtNowTitle.Text = $(if ($script:NextUp -and $script:Queue.Count) { "Next up: $($script:Queue[0].Singer)  ·  $($script:Queue[0].Song.Title)" } else { 'Nothing playing' })
        $ui.TxtNowSinger.Text = $(if ($script:NextUp -and $script:Queue.Count) { 'Play starts it' } else { 'Pick a song and press Sing now, or add singers to the queue' })
        $ui.TxtPlayIcon.Text = [char]0xE768; $ui.TxtPlayWord.Text = 'Play'
        $ui.TxtTime.Text = '0:00 / 0:00'
        $script:SettingBar = $true; $ui.SldSeek.Value = 0; $script:SettingBar = $false
    }
    foreach ($b in 'BtnStop', 'BtnBack', 'BtnFwd', 'SldSeek') { $ui[$b].IsEnabled = [bool]$n }
    # CD+G and video words are part of the picture, so only lyrics and MIDI words can be moved
    foreach ($b in 'BtnWordsSooner', 'BtnWordsLater') { $ui[$b].IsEnabled = [bool]($n -and $n.Kind -notin 'CD+G', 'Video') }
}

function Start-NextInQueue {
    $q = $script:Queue | Select-Object -First 1
    if (-not $q) { Set-Status 'The queue is empty.' 'Warn'; return }
    $script:Queue.RemoveAt(0)
    Save-Queue
    Start-Song $q.Song $q.Singer
}

function Invoke-Play {
    <# The big Play button: pause or carry on; else the next singer; else the picked song. #>
    if ($script:Now) { Switch-Pause; return }
    if ($script:Queue.Count) { Start-NextInQueue; return }
    $s = $script:UI.LstSongs.SelectedItem
    if ($s) { Start-Song $s } else { Set-Status 'Pick a song first.' 'Warn' }
}
#endregion PLAYER

#region SCREEN
# ---------------------------------------------------------------------------
#  The song list, tabs, folders and queue on screen
# ---------------------------------------------------------------------------
function Show-Songs {
    $ui = $script:UI
    if (-not $ui) { return }
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Songs)
    $sort = switch ($ui.CmbSort.SelectedIndex) { 1 { 'Title' } 2 { 'Most' } 3 { 'Kind' } default { 'Artist' } }
    [KpCore.View]::Apply($view, $ui.TxtFind.Text, $script:Tab, $sort)
    $shown = $ui.LstSongs.Items.Count
    $ui.TxtNoSongs.Visibility = if ($shown) { 'Collapsed' } else { 'Visible' }
    $ui.TxtNoSongs.Text = if (-not @($script:Settings.Folders).Count) {
        "No karaoke folders yet.`n`nAdd folder... (below) picks a folder with your karaoke files in it: CD+G songs (a .cdg with its .mp3, or both in a zip), LRC lyrics with their music, MIDI karaoke (.kar) or karaoke videos.`n`nNo karaoke files? Get words... (at the top) lets you sing along with the songs in your own music."
    } elseif ($script:Scan) { 'Looking for songs...' }
    elseif (-not $script:Songs.Count) { 'No karaoke songs found in these folders. Help lists the kinds of files it plays.' }
    elseif ($script:Tab -eq 'Fav' -and -not $ui.TxtFind.Text) { 'No favourites yet: the star beside a song marks it.' }
    elseif ($script:Tab -eq 'Recent' -and -not $ui.TxtFind.Text) { 'Nothing sung yet.' }
    elseif ($script:Tab -eq 'Sing' -and -not $ui.TxtFind.Text) { "No sing-along songs yet.`n`nGet words... (at the top) finds the timed words for the songs in your own music, so you can sing along with the original singers." }
    else { 'No songs match.' }
    Update-Tabs
}

function Update-Tabs {
    $ui = $script:UI
    if (-not $ui) { return }
    $c = [KpCore.Store]::Counts($script:Songs); $fav = $c[0]; $rec = $c[1]; $sing = $c[2]
    $tabs = @(
        [pscustomobject]@{ Key = ''; Name = 'All songs'; Count = '{0:N0}' -f $script:Songs.Count }
        [pscustomobject]@{ Key = 'Fav'; Name = 'Favourites'; Count = '{0:N0}' -f $fav }
        [pscustomobject]@{ Key = 'Recent'; Name = 'Recently sung'; Count = '{0:N0}' -f $rec }
        [pscustomobject]@{ Key = 'Sing'; Name = 'Sing-along'; Count = '{0:N0}' -f $sing }
    )
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = $tabs
    $ui.LstTabs.SelectedItem = $tabs | Where-Object { $_.Key -eq $script:Tab } | Select-Object -First 1
    $script:TabsLoading = $false
}

function Show-Folders {
    $ui = $script:UI
    $rows = foreach ($f in @($script:Settings.Folders)) {
        $ok = Test-Path -LiteralPath $f
        $what = if ($f -eq $script:Settings.WordsFolder) { '  (words from Get words)' } else { '' }
        [pscustomobject]@{ Path = $f; Info = $(if ($ok) { "$f$what" } else { "$f  (can't reach it)" }); InfoBrush = $(if ($ok) { Get-Brush 'Ink' } else { Get-Brush 'Warn' }) }
    }
    $ui.LstFolders.ItemsSource = @($rows)
    $ui.TxtNoFolders.Visibility = if (@($rows).Count) { 'Collapsed' } else { 'Visible' }
    $ui.BtnRemoveFolder.IsEnabled = $false
}

function Show-QueueState {
    $ui = $script:UI
    if (-not $ui) { return }
    $i = 0; foreach ($q in $script:Queue) { $i++; $q.Number = $i }
    $ui.TxtQueueCount.Text = switch ($script:Queue.Count) { 0 { 'empty' } 1 { '1 singer waiting' } default { "$($script:Queue.Count) singers waiting" } }
    $ui.TxtNoQueue.Visibility = if ($script:Queue.Count) { 'Collapsed' } else { 'Visible' }
    $ui.BtnPlayNext.IsEnabled = [bool]$script:Queue.Count
    $ui.BtnClearQueue.IsEnabled = [bool]$script:Queue.Count
    $sel = $ui.LstQueue.SelectedIndex
    $ui.BtnUp.IsEnabled = $sel -gt 0
    $ui.BtnDown.IsEnabled = $sel -ge 0 -and $sel -lt $script:Queue.Count - 1
    $ui.BtnRemoveQueue.IsEnabled = $sel -ge 0
    if (-not $script:Now) { Show-NowPlaying; if ($script:NextUp) { Show-StageState } }
}

function Add-ToQueue {
    $s = $script:UI.LstSongs.SelectedItem
    if (-not $s) { Set-Status 'Pick a song first.' 'Warn'; return }
    $singers = @($script:Settings.Singers | Select-Object -First 12)
    $name = Read-AppText "Who's singing $($s.Title)?" 'Add to queue' '' 'Add to queue' $singers
    if ($null -eq $name) { return }
    $name = $name.Trim()
    $q = New-Object KpCore.QueueItem
    $q.Singer = $(if ($name) { $name } else { 'Someone' }); $q.Song = $s
    $script:Queue.Add($q)
    if (-not $script:Now) { $script:NextUp = $true }
    if ($name) { $script:Settings.Singers = @($name) + @($script:Settings.Singers | Where-Object { $_ -ne $name }) | Select-Object -First 30; Save-AppSetting }
    Save-Queue
    Set-Status "$($q.Singer) is in the queue with $($s.Title) ($($script:Queue.Count) waiting)."
}

function Move-QueueItem([int]$By) {
    $ui = $script:UI
    $i = $ui.LstQueue.SelectedIndex
    $j = $i + $By
    if ($i -lt 0 -or $j -lt 0 -or $j -ge $script:Queue.Count) { return }
    $script:Queue.Move($i, $j)
    $ui.LstQueue.SelectedIndex = $j
    Save-Queue
}

function Remove-QueueItem {
    $ui = $script:UI
    $i = $ui.LstQueue.SelectedIndex
    if ($i -lt 0) { return }
    $script:Queue.RemoveAt($i)
    if ($script:Queue.Count) { $ui.LstQueue.SelectedIndex = [Math]::Min($i, $script:Queue.Count - 1) }
    Save-Queue
}

function Clear-Queue {
    if (-not $script:Queue.Count) { return }
    if (-not (Show-AppMessage $(if ($script:Queue.Count -eq 1) { 'Take the one singer out of the queue?' } else { "Take all $($script:Queue.Count) singers out of the queue?" }) 'Clear queue' 'Clear queue' 'Keep them')) { return }
    $script:Queue.Clear(); $script:AutoAt = $null; $script:NextUp = $false
    Save-Queue
    if (-not $script:Now) { Show-StageState }
}

function Switch-Favourite([KpCore.Song]$Song) {
    if (-not $Song) { return }
    $Song.Favourite = -not $Song.Favourite
    Save-Known $Song; Update-Tabs
    if ($script:Tab -eq 'Fav') { Show-Songs }
}

function Select-Surprise {
    $ui = $script:UI
    $n = $ui.LstSongs.Items.Count
    if (-not $n) { Set-Status 'No songs to pick from.' 'Warn'; return }
    $ui.LstSongs.SelectedIndex = Get-Random -Maximum $n
    $ui.LstSongs.ScrollIntoView($ui.LstSongs.SelectedItem)
    Set-Status "How about $($ui.LstSongs.SelectedItem.Title)?"
}

function Add-Folder {
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Pick a folder with karaoke files in it (subfolders are read too)'
    $dlg.ShowNewFolderButton = $false
    if ($dlg.ShowDialog() -ne 'OK') { return }
    $p = $dlg.SelectedPath.TrimEnd('\')
    if ($p.Length -eq 2) { $p += '\' }
    if (@($script:Settings.Folders) -contains $p) { Set-Status 'That folder is already in the list.'; return }
    $script:Settings.Folders = @($script:Settings.Folders) + $p
    Save-AppSetting; Show-Folders; Start-Scan
}

function Start-GetWords {
    <# Get words... asks where the words go (the first time) and which music folder to read. #>
    if ($script:Fetch) { return }
    if ($script:Scan) { Set-Status 'Wait until it has finished looking for songs.' 'Warn'; return }
    if (-not $script:Settings.WordsFolder) {
        $words = Join-Path ([Environment]::GetFolderPath('MyMusic')) 'Karaoke Words'
        $use = Show-AppMessage -Title 'Get words' -YesText 'Use this folder' -NoText 'Pick another...' -Text ("Get words finds the timed words for the songs in your own music, so you can sing along with the original singers. The words come free from lrclib.net.`n`nThey're saved as .lrc files in a folder of their own:`n$words`n`nYour music files are only read, never changed.")
        if (-not $use) {
            $dlg = New-Object HomeTools.FolderDialog
            $dlg.Description = 'Pick a folder for the words (they are kept apart from your music)'
            $dlg.ShowNewFolderButton = $true
            if ($dlg.ShowDialog() -ne 'OK') { return }
            $words = $dlg.SelectedPath
        }
        $script:Settings.WordsFolder = $words
        Save-AppSetting
    }
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Pick your music folder: Get words looks for the words of every song in it (subfolders too)'
    $dlg.ShowNewFolderButton = $false
    if ($script:Settings.MusicFolder -and (Test-Path -LiteralPath $script:Settings.MusicFolder)) { $dlg.SelectedPath = $script:Settings.MusicFolder }
    if ($dlg.ShowDialog() -ne 'OK') { return }
    Invoke-GetWords $dlg.SelectedPath
}

function Invoke-GetWords([string]$Music) {
    <# Starts looking for words (in the background) for the songs in $Music. #>
    $words = $script:Settings.WordsFolder
    if ($Music.TrimEnd('\') -eq $words.TrimEnd('\')) { Set-Status 'That is the words folder: pick the folder your music is in.' 'Warn'; return }
    $script:Settings.MusicFolder = $Music
    # The words folder is one of the karaoke folders, so its songs show in the list
    if (-not (@($script:Settings.Folders) -contains $words)) { $script:Settings.Folders = @($script:Settings.Folders) + $words }
    Save-AppSetting; Show-Folders
    $agent = "Karaoke-Sing-Along/$($script:AppVersion) ($($script:RepoUrl))"
    $script:Fetch = New-Object KpCore.WordsFetcher $words, $script:MissesPath, $agent, ($script:Settings.TitleFirst -eq 'True')
    if ($env:KARAOKE_SINGALONG_LRCLIB) { $script:Fetch.Api = $env:KARAOKE_SINGALONG_LRCLIB }   # tests only
    $script:Fetch.Start($Music)
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkLabel.Text = 'Getting words...'
    $ui.BtnWords.IsEnabled = $false; $ui.BtnRescan.IsEnabled = $false
    $script:WordsTimer.Start()
}

function Update-GetWords {
    $f = $script:Fetch
    if (-not $f) { $script:WordsTimer.Stop(); return }
    $ui = $script:UI
    $ui.WorkLabel.Text = if ($f.Total) { 'Getting words: {0:N0} of {1:N0} songs checked, words found for {2:N0}' -f $f.Checked, $f.Total, $f.Saved } else { $f.Current }
    $ui.WorkLabel.ToolTip = $f.Current
    if (-not $f.Done) { return }
    $script:WordsTimer.Stop(); $script:Fetch = $null
    $ui.WorkPanel.Visibility = 'Collapsed'
    $ui.BtnWords.IsEnabled = $true; $ui.BtnRescan.IsEnabled = $true
    $parts = @()
    if ($f.Had) { $parts += '{0:N0} already had words' -f $f.Had }
    if ($f.Missed) { $parts += 'no timed words on lrclib.net for {0:N0}' -f $f.Missed }
    if ($f.Skipped) { $parts += '{0:N0} not found last time (skipped)' -f $f.Skipped }
    if ($f.NoName) { $parts += '{0:N0} with no artist or title in their tags or file name' -f $f.NoName }
    $msg = $(if ($f.Stop) { 'Stopped. ' } else { '' }) + $(switch ($f.Saved) { 0 { 'No new words.' } 1 { 'Got the words for 1 song.' } default { 'Got the words for {0:N0} songs.' -f $f.Saved } })
    if ($parts.Count) { $p = $parts -join ', '; $msg += ' ' + $p.Substring(0, 1).ToUpper() + $p.Substring(1) + '.' }
    if ($f.Error) { $msg += " Problem: $($f.Error)" }
    Set-Status $msg $(if ($f.Error) { 'Warn' } else { 'Soft' })
    if ($f.Saved -or $f.Had) { $script:Tab = 'Sing' }
    $script:ScanNote = @{ Text = $msg; Warn = [bool]$f.Error }   # shown again when the list has been read
    Start-Scan
}

function Remove-Folder {
    $sel = $script:UI.LstFolders.SelectedItem
    if (-not $sel) { return }
    $script:Settings.Folders = @($script:Settings.Folders | Where-Object { $_ -ne $sel.Path })
    Save-AppSetting
    $keep = New-Object 'System.Collections.Generic.List[KpCore.Song]'
    $root = $sel.Path.TrimEnd('\') + '\'
    foreach ($s in $script:Songs) { if (-not $s.FilePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $keep.Add($s) } }
    Set-Library $keep; Save-Library; Show-Folders
    Set-Status "Took $($sel.Path) off the list (the files aren't touched)."
}

# ---------------------------------------------------------------------------
#  The sing screen: a full-screen stage on a second screen or TV
# ---------------------------------------------------------------------------
function Switch-SingScreen {
    if ($script:SingWindow) { $script:SingWindow.Close(); return }
    $w = New-Object Windows.Window
    $w.Title = "$script:AppName - sing screen"
    $w.WindowStyle = 'None'; $w.ResizeMode = 'NoResize'; $w.Background = [Windows.Media.Brushes]::Black
    $w.ShowInTaskbar = $true; $w.Icon = $script:Window.Icon
    $holder = New-Object Windows.Controls.Border
    $w.Content = $holder
    $st = New-Stage $holder
    # The other screen if there is one (a TV), else this one
    $screens = [System.Windows.Forms.Screen]::AllScreens
    $mine = [System.Windows.Forms.Screen]::FromHandle((New-Object Windows.Interop.WindowInteropHelper $script:Window).Handle)
    $target = ($screens | Where-Object { $_.DeviceName -ne $mine.DeviceName } | Select-Object -First 1)
    if (-not $target) { $target = $mine }
    $src = [Windows.PresentationSource]::FromVisual($script:Window)
    $scale = if ($src) { $src.CompositionTarget.TransformToDevice.M11 } else { 1.0 }
    $b = $target.Bounds
    $w.WindowStartupLocation = 'Manual'
    $w.Left = $b.Left / $scale; $w.Top = $b.Top / $scale; $w.Width = $b.Width / $scale; $w.Height = $b.Height / $scale
    $w.Add_Loaded({ $this.WindowState = 'Maximized' })
    $w.Add_KeyDown({ param($s, $e)
        switch ($e.Key) {
            'Escape' { $s.Close(); $e.Handled = $true }
            'F11' { $s.Close(); $e.Handled = $true }
            'Space' { Invoke-Safely { Invoke-Play }; $e.Handled = $true }
            'Left' { Invoke-Safely { Move-Position ((Get-Position) - 10000) }; $e.Handled = $true }
            'Right' { Invoke-Safely { Move-Position ((Get-Position) + 10000) }; $e.Handled = $true }
            'OemCloseBrackets' { Invoke-Safely { Move-Words 200 }; $e.Handled = $true }
            'OemOpenBrackets' { Invoke-Safely { Move-Words -200 }; $e.Handled = $true }
        }
    })
    $w.Add_MouseDoubleClick({ $this.Close() })
    $w.Tag = $st
    $w.Add_Closed({ [void]$script:Stages.Remove($this.Tag); $script:SingWindow = $null; $script:UI.BtnSing.Content = 'Sing screen' })
    $script:SingWindow = $w
    $script:UI.BtnSing.Content = 'Close sing screen'
    $w.Show()
    Show-StageState
    Set-Status $(if ($target -eq $mine) { 'Sing screen is open on this screen: Esc or a double-click closes it.' } else { 'Sing screen is open on the other screen: Esc or a double-click there closes it.' })
}
#endregion SCREEN

# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1360" Height="860" MinWidth="1040" MinHeight="640" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnWords" Content="Get words..." ToolTip="Find the timed words for the songs in your own music, so you can sing along with the original singers (free, from lrclib.net)"/>
          <Button x:Name="BtnSing" Content="Sing screen" ToolTip="Show the words full screen on a second screen or TV (F11)"/>
          <Button x:Name="BtnRescan" Content="Look again" Margin="0" ToolTip="Read the karaoke folders again"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Karaoke Sing-Along" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLook" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*" MinWidth="420"/><ColumnDefinition Width="14"/><ColumnDefinition Width="1.25*"/></Grid.ColumnDefinitions>

      <!-- Songs -->
      <DockPanel>
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemContainerStyle>
            <Style TargetType="ListBoxItem">
              <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="15"/>
              <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
                <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="10,5,10,3" Margin="0,0,6,4">
                  <StackPanel>
                    <ContentPresenter Margin="0,0,0,4"/>
                    <Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/>
                  </StackPanel>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
                  <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate></Setter.Value></Setter>
            </Style>
          </ListBox.ItemContainerStyle>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Foreground="{Ink}" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <TextBlock Text="Sort" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
            <ComboBox x:Name="CmbSort" Width="130" SelectedIndex="0">
              <ComboBoxItem Content="Artist"/><ComboBoxItem Content="Title"/><ComboBoxItem Content="Most sung"/><ComboBoxItem Content="Type"/>
            </ComboBox>
          </StackPanel>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only songs with these words (title, artist, type or file name)"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find a song or artist" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>
        <Border x:Name="WorkPanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed">
          <DockPanel>
            <Button x:Name="BtnStopWork" DockPanel.Dock="Right" Content="Stop" Style="{StaticResource Small}" Margin="14,0,0,0" VerticalAlignment="Center"/>
            <StackPanel VerticalAlignment="Center">
              <TextBlock x:Name="WorkLabel" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
              <ProgressBar IsIndeterminate="True" Height="6" Margin="0,8,0,0" Foreground="{Accent}" Background="{Band}" BorderThickness="0"/>
            </StackPanel>
          </DockPanel>
        </Border>
        <Border DockPanel.Dock="Bottom" Style="{StaticResource Card}" Padding="12,10" Margin="0,10,0,0">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Grid.RowDefinitions><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
            <TextBlock Text="Folders" FontWeight="SemiBold" FontSize="12.5" VerticalAlignment="Top" Margin="0,6,12,0"/>
            <Grid Grid.Column="1" Margin="0,4,0,0">
              <TextBlock x:Name="TxtNoFolders" Text="None yet." Foreground="{Soft}" FontSize="12" Margin="0,2,0,0"/>
              <ListBox x:Name="LstFolders" BorderThickness="0" Background="Transparent" MaxHeight="70" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
                <ListBox.ItemContainerStyle>
                  <Style TargetType="ListBoxItem" BasedOn="{StaticResource {x:Type ListBoxItem}}"><Setter Property="Margin" Value="0"/></Style>
                </ListBox.ItemContainerStyle>
                <ListBox.ItemTemplate><DataTemplate>
                  <TextBlock Text="{Binding Info}" Foreground="{Binding InfoBrush}" FontSize="12" ToolTip="{Binding Path}" TextTrimming="CharacterEllipsis" Margin="-6,-4"/>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
            </Grid>
            <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top" Margin="8,0,0,4">
              <Button x:Name="BtnAddFolder" Content="Add folder..." Style="{StaticResource Small}"/>
              <Button x:Name="BtnRemoveFolder" Content="Remove folder" Style="{StaticResource Small}" Margin="0" IsEnabled="False" ToolTip="Take the picked folder off the list (the files aren't touched)"/>
            </StackPanel>
            <TextBlock Grid.Row="1" Text="Names" FontWeight="SemiBold" FontSize="12.5" VerticalAlignment="Center" Margin="0,6,12,0"/>
            <StackPanel Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="2" Orientation="Horizontal" Margin="0,6,0,0">
              <ComboBox x:Name="CmbNames" Width="170" ToolTip="How your karaoke files are named">
                <ComboBoxItem Content="Artist - Title"/><ComboBoxItem Content="Title - Artist"/>
              </ComboBox>
              <TextBlock Text="Disc and track codes at the front are left out." Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="10,0,0,0" TextTrimming="CharacterEllipsis"/>
            </StackPanel>
          </Grid>
        </Border>
        <WrapPanel DockPanel.Dock="Bottom" Margin="0,10,0,0">
          <Button x:Name="BtnSingNow" Style="{StaticResource Accent}" ToolTip="Start the picked song now (or double-click it)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE720;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Sing now"/></StackPanel>
          </Button>
          <Button x:Name="BtnAddQueue" Content="Add to queue..." ToolTip="Put a singer in the queue with the picked song"/>
          <Button x:Name="BtnSurprise" Content="Surprise me" ToolTip="Pick a song at random from the list"/>
          <Button x:Name="BtnShowFile" Content="Show in folder" Margin="0"/>
        </WrapPanel>
        <Border Style="{StaticResource Card}" Padding="6">
          <Grid>
            <TextBlock x:Name="TxtNoSongs" Foreground="{Soft}" TextWrapping="Wrap" Margin="10,8" LineHeight="20"/>
            <ListBox x:Name="LstSongs" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling">
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel>
                  <Border DockPanel.Dock="Left" Width="54" Height="24" CornerRadius="5" Background="{Band}" BorderBrush="{Line}" BorderThickness="1" Margin="0,0,12,0" VerticalAlignment="Center">
                    <TextBlock Text="{Binding Badge}" FontSize="10.5" FontWeight="SemiBold" Foreground="{Accent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                  </Border>
                  <Button DockPanel.Dock="Right" Tag="{Binding}" Content="{Binding Star}" FontFamily="Segoe MDL2 Assets" FontSize="16" Foreground="{Gold}" Background="Transparent" BorderThickness="0"
                          Padding="8,6" Margin="8,0,0,0" VerticalAlignment="Center" Cursor="Hand" ToolTip="Favourite">
                    <Button.Template><ControlTemplate TargetType="Button"><Border x:Name="B" Background="Transparent" CornerRadius="6" Padding="{TemplateBinding Padding}"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                      <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Button.Template>
                  </Button>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="{Binding Title}" FontWeight="SemiBold" FontSize="14.5" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                    <TextBlock x:Name="PlayedLine" Text="{Binding Played}" Foreground="{Accent}" FontSize="11.5" Margin="0,2,0,0"/>
                  </StackPanel>
                </DockPanel>
                <DataTemplate.Triggers>
                  <DataTrigger Binding="{Binding Plays}" Value="0"><Setter TargetName="PlayedLine" Property="Visibility" Value="Collapsed"/></DataTrigger>
                </DataTemplate.Triggers>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </Border>
      </DockPanel>

      <!-- Stage, controls and queue -->
      <Grid Grid.Column="2">
        <Grid.RowDefinitions><RowDefinition Height="*" MinHeight="260"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Border x:Name="StageFrame" CornerRadius="8" ClipToBounds="True" Background="#0B0806" BorderBrush="{Line}" BorderThickness="1">
          <Border x:Name="StageHost" CornerRadius="8"/>
        </Border>
        <Border Grid.Row="1" Style="{StaticResource Card}" Padding="14,10" Margin="0,10,0,0">
          <StackPanel>
            <DockPanel>
              <TextBlock x:Name="TxtTime" DockPanel.Dock="Right" Foreground="{Soft}" FontSize="13" VerticalAlignment="Center" Margin="12,0,0,0"/>
              <StackPanel>
                <TextBlock x:Name="TxtNowTitle" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="TxtNowSinger" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
              </StackPanel>
            </DockPanel>
            <Slider x:Name="SldSeek" Margin="0,8,0,4" Minimum="0" Maximum="1" ToolTip="Go to any part of the song"/>
            <DockPanel Margin="0,4,0,0">
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                <TextBlock Text="&#xE767;" FontFamily="Segoe MDL2 Assets" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,8,0" ToolTip="Volume"/>
                <Slider x:Name="SldVolume" Width="120" Minimum="0" Maximum="100" ToolTip="Volume"/>
              </StackPanel>
              <StackPanel Orientation="Horizontal">
                <Button x:Name="BtnPlay" Style="{StaticResource Accent}" MinWidth="104" ToolTip="Play or pause (Space)">
                  <StackPanel Orientation="Horizontal"><TextBlock x:Name="TxtPlayIcon" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock x:Name="TxtPlayWord"/></StackPanel>
                </Button>
                <Button x:Name="BtnStop" Style="{StaticResource Icon}" Content="&#xE71A;" ToolTip="Stop the song"/>
                <Button x:Name="BtnBack" Content="&#x2212;10 s" Padding="10,6" Margin="0,0,6,0" ToolTip="Back 10 seconds (Left)"/>
                <Button x:Name="BtnFwd" Content="+10 s" Padding="10,6" Margin="0,0,6,0" ToolTip="On 10 seconds (Right)"/>
                <Button x:Name="BtnWordsSooner" Content="Words sooner" Padding="10,6" Margin="10,0,6,0" ToolTip="If the words light up too late, bring them 0.2 seconds sooner (]). Remembered for this song."/>
                <Button x:Name="BtnWordsLater" Content="Words later" Padding="10,6" Margin="0,0,6,0" ToolTip="If the words light up too early, make them 0.2 seconds later ([). Remembered for this song."/>
              </StackPanel>
            </DockPanel>
          </StackPanel>
        </Border>
        <Border Grid.Row="2" Style="{StaticResource Card}" Padding="14,10" Margin="0,10,0,0">
          <DockPanel>
            <DockPanel DockPanel.Dock="Top">
              <CheckBox x:Name="ChkAutoNext" DockPanel.Dock="Right" Content="Start the next song by itself" FontSize="12.5" VerticalAlignment="Center" ToolTip="When a song ends, the next singer's song starts 10 seconds later"/>
              <StackPanel Orientation="Horizontal">
                <TextBlock Text="Karaoke night queue" FontWeight="SemiBold" FontSize="15"/>
                <TextBlock x:Name="TxtQueueCount" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="10,1,0,0"/>
              </StackPanel>
            </DockPanel>
            <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <Button x:Name="BtnPlayNext" Content="Play next" Style="{StaticResource SmallAccent}" ToolTip="Start the singer at the top of the queue"/>
              <Button x:Name="BtnUp" Content="Up" Style="{StaticResource Small}"/>
              <Button x:Name="BtnDown" Content="Down" Style="{StaticResource Small}"/>
              <Button x:Name="BtnRemoveQueue" Content="Remove" Style="{StaticResource Small}"/>
              <Button x:Name="BtnClearQueue" Content="Clear queue" Style="{StaticResource Small}" Margin="0"/>
            </WrapPanel>
            <Grid Height="132" Margin="0,8,0,0">
              <TextBlock x:Name="TxtNoQueue" Text="Nobody waiting. Pick a song, then Add to queue... to put a singer in." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="4,4"/>
              <ListBox x:Name="LstQueue" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
                <ListBox.ItemContainerStyle>
                  <Style TargetType="ListBoxItem" BasedOn="{StaticResource {x:Type ListBoxItem}}"><Setter Property="Margin" Value="0"/></Style>
                </ListBox.ItemContainerStyle>
                <ListBox.ItemTemplate><DataTemplate>
                  <DockPanel Margin="-4,-3">
                    <TextBlock DockPanel.Dock="Left" Width="26" Foreground="{Soft}" FontSize="13" Text="{Binding Number}"/>
                    <TextBlock Text="{Binding Singer}" FontWeight="SemiBold" FontSize="13.5" Width="130" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding What}" Foreground="{Soft}" FontSize="13" TextTrimming="CharacterEllipsis"/>
                  </DockPanel>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
            </Grid>
          </DockPanel>
        </Border>
      </Grid>
    </Grid>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1360, $area.Width * 0.76))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(860, $area.Height * 0.84))
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    $icon = Get-AppIcon
    if ($icon) { $window.Icon = $icon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnWords', 'BtnSing', 'BtnRescan', 'BtnLook', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'LstTabs', 'CmbSort', 'BtnClearFind', 'TxtFind', 'TxtFindHint',
                   'WorkPanel', 'WorkLabel', 'BtnStopWork', 'TxtNoFolders', 'LstFolders', 'BtnAddFolder', 'BtnRemoveFolder', 'CmbNames', 'BtnSingNow', 'BtnAddQueue', 'BtnSurprise', 'BtnShowFile',
                   'TxtNoSongs', 'LstSongs', 'StageHost', 'TxtTime', 'TxtNowTitle', 'TxtNowSinger', 'SldSeek', 'SldVolume', 'BtnPlay', 'TxtPlayIcon', 'TxtPlayWord', 'BtnStop', 'BtnBack', 'BtnFwd', 'BtnWordsSooner', 'BtnWordsLater',
                   'ChkAutoNext', 'TxtQueueCount', 'BtnPlayNext', 'BtnUp', 'BtnDown', 'BtnRemoveQueue', 'BtnClearQueue', 'TxtNoQueue', 'LstQueue') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Karaoke-Sing-Along.png'

    $script:Tick = New-Object Windows.Threading.DispatcherTimer ([Windows.Threading.DispatcherPriority]::Render)
    $script:Tick.Interval = [TimeSpan]::FromMilliseconds(33); $script:Tick.Add_Tick({ try { Update-Playing } catch { $script:Tick.Stop(); Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; Set-Status "Playing stopped: $($_.Exception.Message)" 'Bad' } })
    $script:ScanTimer = New-Object Windows.Threading.DispatcherTimer
    $script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds(250); $script:ScanTimer.Add_Tick({ Invoke-Safely { Update-Scan } })
    $script:WordsTimer = New-Object Windows.Threading.DispatcherTimer
    $script:WordsTimer.Interval = [TimeSpan]::FromMilliseconds(300); $script:WordsTimer.Add_Tick({ Invoke-Safely { Update-GetWords } })

    $script:MainStage = New-Stage $ui.StageHost
    $script:Media.Add_MediaOpened({
        $n = $script:Now
        if (-not $n) { return }
        $n.Ready = $true
        if ($n.Kind -eq 'Video' -and $script:Media.NaturalVideoWidth -gt 0) { $script:VideoDrawing.Rect = New-Object Windows.Rect 0, 0, $script:Media.NaturalVideoWidth, $script:Media.NaturalVideoHeight }
    })
    $script:Media.Add_MediaEnded({ Invoke-Safely { Complete-Song } })
    $script:Media.Add_MediaFailed({ param($s, $e)
        $n = $script:Now
        Stop-Song
        $why = $e.ErrorException.Message
        Write-AppLog "Couldn't play $(if ($n) { $n.Song.FilePath }): $why"
        $what = if ($n) { ":`n$($n.Song.FileName)" } else { '' }
        [void](Show-AppMessage "Windows couldn't play this file$what`n`nThe file may be damaged, or Windows may need a codec for it from the Microsoft Store (such as the free Web Media Extensions for .ogg files).")
    })

    $setLook = { $ui.BtnLook.Content = switch ($script:Settings.Look) { 'Dark' { 'Look: Dark' } 'System' { 'Look: Auto' } default { 'Look: Light' } } }
    & $setLook
    $ui.BtnLook.ToolTip = 'Light, dark, or the same as Windows. Used the next time the app starts.'
    $ui.BtnLook.Add_Click({
        $script:Settings.Look = switch ($script:Settings.Look) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
        Save-AppSetting; & $setLook
        Set-Status 'Look saved. It is used the next time the app starts.'
    })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })

    # Songs
    $ui.LstTabs.Add_SelectionChanged({ if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }; $script:Tab = $ui.LstTabs.SelectedItem.Key; Invoke-Safely { Show-Songs } })
    $ui.CmbSort.Add_SelectionChanged({ if ($script:UI) { Invoke-Safely { Show-Songs } } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; [void]$ui.TxtFind.Focus() })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; Invoke-Safely { Show-Songs } })
    $ui.LstSongs.Add_MouseDoubleClick({ param($s, $e) if ($e.OriginalSource -is [Windows.FrameworkElement] -and $e.OriginalSource.TemplatedParent -is [Windows.Controls.Button]) { return }; if ($ui.LstSongs.SelectedItem) { Invoke-Safely { Start-Song $ui.LstSongs.SelectedItem } } })
    $ui.LstSongs.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{ param($s, $e)
        $b = $e.OriginalSource
        if ($b -is [Windows.Controls.Button] -and $b.Tag -is [KpCore.Song]) { Invoke-Safely { Switch-Favourite $b.Tag }; $e.Handled = $true } })
    $ui.BtnSingNow.Add_Click({ Invoke-Safely { Start-Song $ui.LstSongs.SelectedItem } })
    $ui.BtnAddQueue.Add_Click({ Invoke-Safely { Add-ToQueue } })
    $ui.BtnSurprise.Add_Click({ Invoke-Safely { Select-Surprise } })
    $ui.BtnShowFile.Add_Click({ $s = $ui.LstSongs.SelectedItem; if ($s) { Start-Process explorer.exe "/select,`"$($s.FilePath)`"" } else { Set-Status 'Pick a song first.' 'Warn' } })
    $ui.BtnRescan.Add_Click({ Invoke-Safely { Start-Scan } })
    $ui.BtnStopWork.Add_Click({ foreach ($j in @($script:Scan, $script:Fetch)) { if ($j) { $j.Stop = $true; $ui.WorkLabel.Text = 'Stopping...' } } })
    $ui.BtnWords.Add_Click({ Invoke-Safely { Start-GetWords } })
    $ui.BtnAddFolder.Add_Click({ Invoke-Safely { Add-Folder } })
    $ui.BtnRemoveFolder.Add_Click({ Invoke-Safely { Remove-Folder } })
    $ui.LstFolders.Add_SelectionChanged({ $ui.BtnRemoveFolder.IsEnabled = [bool]$ui.LstFolders.SelectedItem })
    $ui.CmbNames.SelectedIndex = if ($script:Settings.TitleFirst -eq 'True') { 1 } else { 0 }
    $ui.CmbNames.Add_SelectionChanged({
        $tf = if ($ui.CmbNames.SelectedIndex -eq 1) { 'True' } else { 'False' }
        if ($tf -eq $script:Settings.TitleFirst) { return }
        $script:Settings.TitleFirst = $tf; Save-AppSetting
        Invoke-Safely { Start-Scan }
    })

    # Playing
    $ui.BtnPlay.Add_Click({ Invoke-Safely { Invoke-Play } })
    $ui.BtnStop.Add_Click({ Invoke-Safely { Stop-Song } })
    $ui.BtnBack.Add_Click({ Invoke-Safely { Move-Position ((Get-Position) - 10000) } })
    $ui.BtnFwd.Add_Click({ Invoke-Safely { Move-Position ((Get-Position) + 10000) } })
    $ui.BtnWordsSooner.Add_Click({ Invoke-Safely { Move-Words 200 } })
    $ui.BtnWordsLater.Add_Click({ Invoke-Safely { Move-Words -200 } })
    $ui.SldSeek.AddHandler([Windows.Controls.Primitives.Thumb]::DragStartedEvent, [Windows.Controls.Primitives.DragStartedEventHandler]{ $script:Dragging = $true })
    $ui.SldSeek.AddHandler([Windows.Controls.Primitives.Thumb]::DragCompletedEvent, [Windows.Controls.Primitives.DragCompletedEventHandler]{ $script:Dragging = $false; Invoke-Safely { Move-Position ($ui.SldSeek.Value * 1000) } })
    $ui.SldSeek.Add_ValueChanged({ if (-not $script:SettingBar -and -not $script:Dragging -and $script:Now) { Invoke-Safely { Move-Position ($ui.SldSeek.Value * 1000) } } })
    $ui.SldVolume.Value = [double]$script:Settings.Volume
    $ui.SldVolume.Add_ValueChanged({
        $script:Settings.Volume = [string][int]$ui.SldVolume.Value
        $script:Media.Volume = $ui.SldVolume.Value / 100
        if ($script:Now -and $script:Now.Kind -eq 'MIDI') { [KpCore.Midi]::SetVolume($ui.SldVolume.Value / 100) }
    })
    $ui.BtnSing.Add_Click({ Invoke-Safely { Switch-SingScreen } })

    # Queue
    $ui.LstQueue.ItemsSource = $script:Queue
    $ui.LstQueue.Add_SelectionChanged({ Show-QueueState })
    $ui.LstQueue.Add_MouseDoubleClick({ $i = $ui.LstQueue.SelectedIndex; if ($i -gt 0) { $script:Queue.Move($i, 0); Save-Queue }; if ($i -ge 0) { Invoke-Safely { Start-NextInQueue } } })
    $ui.BtnPlayNext.Add_Click({ Invoke-Safely { Start-NextInQueue } })
    $ui.BtnUp.Add_Click({ Invoke-Safely { Move-QueueItem -1 } })
    $ui.BtnDown.Add_Click({ Invoke-Safely { Move-QueueItem 1 } })
    $ui.BtnRemoveQueue.Add_Click({ Invoke-Safely { Remove-QueueItem } })
    $ui.BtnClearQueue.Add_Click({ Invoke-Safely { Clear-Queue } })
    $ui.ChkAutoNext.IsChecked = $script:Settings.AutoNext -eq 'True'
    $ui.ChkAutoNext.Add_Click({ $script:Settings.AutoNext = [string][bool]$ui.ChkAutoNext.IsChecked; Save-AppSetting; if (-not $ui.ChkAutoNext.IsChecked) { $script:AutoAt = $null; if (-not $script:Now) { Show-StageState } } })

    # Keys: Space pauses, Left/Right jump, F11 sing screen (not while typing)
    $window.Add_PreviewKeyDown({ param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.TextBox]) { return }
        switch ($e.Key) {
            'Space' { Invoke-Safely { Invoke-Play }; $e.Handled = $true }
            'Left' { if ($script:Now) { Invoke-Safely { Move-Position ((Get-Position) - 10000) }; $e.Handled = $true } }
            'Right' { if ($script:Now) { Invoke-Safely { Move-Position ((Get-Position) + 10000) }; $e.Handled = $true } }
            'F11' { Invoke-Safely { Switch-SingScreen }; $e.Handled = $true }
            'OemCloseBrackets' { if ($script:Now) { Invoke-Safely { Move-Words 200 }; $e.Handled = $true } }
            'OemOpenBrackets' { if ($script:Now) { Invoke-Safely { Move-Words -200 }; $e.Handled = $true } }
        }
    })

    $window.Add_ContentRendered({ Invoke-Safely { Clear-TempFiles; Read-Known; Read-Library; Read-Queue; Show-QueueState; Show-Folders; Show-NowPlaying; Start-Scan } })
    $window.Add_Closing({ param($s, $e)
        if ($script:Scan) { $script:Scan.Stop = $true }
        if ($script:Fetch) { $script:Fetch.Stop = $true }
        if ($script:SingWindow) { $script:SingWindow.Close() }
        Stop-Song -Quiet
        Save-Known
        Clear-TempFiles
        $b = $window.RestoreBounds
        if ($b.Width -gt 0 -and $b.Height -gt 0) {
            $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
        }
        Save-AppSetting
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
