<#
.SYNOPSIS
    Quick LAN Share - Share a folder with the phones, tablets and computers on your home network: they open a web page and download from it.

.DESCRIPTION
    PowerShell/WPF tool for sharing folders as a simple web page on the home network.

    Pick one or more folders and press Start sharing. Phones, tablets and other computers on the same
    Wi-Fi scan the QR code (or type the address) and get a simple web page of the folders, where they
    can open or download any file. Sharing is read-only: nothing on the PC can be changed or deleted
    from the page. Only devices on the home network are answered, a PIN can be asked for, and
    sharing stops when the app closes (or after a time you choose).

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Quick LAN Share v<version>\" release folders, their zips and
                                        "Quick LAN Share.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Quick LAN Share

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE); the QR code encoder follows
               Project Nayuki's QR Code generator library (MIT, see THIRD-PARTY-NOTICES.md)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Quick LAN Share v<version>".
$script:AppName     = 'Quick LAN Share'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for sharing folders as a simple web page on the home network'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Quick-LAN-Share'
$script:IsPrivate   = $false
$script:AppId       = 'jason4bury.Quick-LAN-Share'   # taskbar ID; the shortcut made by New-QuickLANShareShortcut.ps1 uses the same one

# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# %APPDATA%\<App Name>, never inside Source\ or a release folder. QLS_DATA_DIR overrides it (for tests). #>
    if ($env:QLS_DATA_DIR) { return $env:QLS_DATA_DIR }
    return (Join-Path $env:APPDATA $script:AppName)
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:ActivityPath = Join-Path $script:DataDir 'activity.log'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look      = 'Light'    # this app's own look: Light, Dark or System
        Folders   = @()        # shared folders: @{ Name; Path }
        Port      = '8090'
        UsePin    = 'False'
        Pin       = ''
        StopAfter = '0'        # minutes; 0 = only when the app closes
        AutoStart = 'False'    # start sharing when the app opens
        Window    = ''
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($p.Name -eq 'Folders') { $s.Folders = @($p.Value | Where-Object { $_.Path } | ForEach-Object { [ordered]@{ Name = [string]$_.Name; Path = [string]$_.Path } }) }
                else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try {
        $o = [ordered]@{}
        foreach ($k in $script:Settings.Keys) { $o[$k] = $script:Settings[$k] }
        $o.Folders = @($script:Settings.Folders | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Path = $_.Path } })
        ConvertTo-Json -InputObject ([pscustomobject]$o) -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}
$script:Settings = Get-AppSetting
$script:UK = [Globalization.CultureInfo]::GetCultureInfo('en-GB')

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

# ---------------------------------------------------------------------------
#  Look of this app: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  (QLS_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # deliberate: the Windows light/dark setting cannot be read, so the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#4A5A70'   # Slate, picked by Jason 2026-12-14
if ($env:QLS_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:QLS_PREVIEW_ACCENT }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#868C99'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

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

#region HELPERS-CS
# ---------------------------------------------------------------------------
#  QR codes and the little web server, in C# (compiled when the app starts).
# ---------------------------------------------------------------------------
$script:HelperCode = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

namespace QuickLanShare
{
    // A small QR code encoder (byte mode, error correction L or M, versions 1-40, automatic mask).
    // Written first for Shopping List, after the structure of Project Nayuki's QR Code generator library
    // (MIT licence, see THIRD-PARTY-NOTICES.md). Works offline; nothing is sent anywhere.
    public static class Qr
    {
        static readonly int[] EccL = { -1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30 };
        static readonly int[] EccM = { -1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28 };
        static readonly int[] BlkL = { -1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25 };
        static readonly int[] BlkM = { -1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49 };

        public static int RawModules(int ver)
        {
            int r = (16 * ver + 128) * ver + 64;
            if (ver >= 2)
            {
                int n = ver / 7 + 2;
                r -= (25 * n - 10) * n - 55;
                if (ver >= 7) r -= 36;
            }
            return r;
        }

        static int EccPerBlock(int ver, bool m) { return m ? EccM[ver] : EccL[ver]; }
        static int Blocks(int ver, bool m) { return m ? BlkM[ver] : BlkL[ver]; }
        public static int DataCodewords(int ver, bool m) { return RawModules(ver) / 8 - EccPerBlock(ver, m) * Blocks(ver, m); }

        // How many bytes fit in one code of this version (byte mode).
        public static int Capacity(int ver, bool m)
        {
            int bits = DataCodewords(ver, m) * 8 - 4 - (ver < 10 ? 8 : 16);
            return bits / 8;
        }

        public static int VersionFor(int length, bool m, int maxVersion)
        {
            for (int v = 1; v <= Math.Min(40, maxVersion); v++) if (Capacity(v, m) >= length) return v;
            return -1;
        }

        // The code for the bytes, as [y, x] (true = dark), or null if they don't fit by maxVersion.
        public static bool[,] Encode(byte[] data, bool levelM, int maxVersion)
        {
            int ver = VersionFor(data.Length, levelM, maxVersion);
            if (ver < 1) return null;
            return EncodeVersion(data, levelM, ver, -1);
        }

        public static bool[,] EncodeVersion(byte[] data, bool levelM, int ver, int forceMask)
        {
            int size = ver * 4 + 17;
            bool[,] mod = new bool[size, size];
            bool[,] fn = new bool[size, size];

            for (int i = 0; i < size; i++) { Set(mod, fn, 6, i, i % 2 == 0); Set(mod, fn, i, 6, i % 2 == 0); }
            Finder(mod, fn, 3, 3, size); Finder(mod, fn, size - 4, 3, size); Finder(mod, fn, 3, size - 4, size);
            int[] al = AlignPos(ver);
            int na = al.Length;
            for (int i = 0; i < na; i++)
                for (int j = 0; j < na; j++)
                {
                    if ((i == 0 && j == 0) || (i == 0 && j == na - 1) || (i == na - 1 && j == 0)) continue;
                    for (int dy = -2; dy <= 2; dy++)
                        for (int dx = -2; dx <= 2; dx++)
                            Set(mod, fn, al[i] + dx, al[j] + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
                }
            DrawFormat(mod, fn, levelM, 0, size);
            if (ver >= 7)
            {
                int rem = ver;
                for (int i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
                int bits = (ver << 12) | rem;
                for (int i = 0; i < 18; i++)
                {
                    bool b = ((bits >> i) & 1) != 0;
                    int a = size - 11 + i % 3, c = i / 3;
                    Set(mod, fn, a, c, b); Set(mod, fn, c, a, b);
                }
            }

            byte[] cw = Codewords(data, ver, levelM);
            int k = 0;
            for (int right = size - 1; right >= 1; right -= 2)
            {
                if (right == 6) right = 5;
                for (int vert = 0; vert < size; vert++)
                    for (int j = 0; j < 2; j++)
                    {
                        int x = right - j;
                        bool upward = ((right + 1) & 2) == 0;
                        int y = upward ? size - 1 - vert : vert;
                        if (!fn[y, x] && k < cw.Length * 8)
                        {
                            mod[y, x] = ((cw[k >> 3] >> (7 - (k & 7))) & 1) != 0;
                            k++;
                        }
                    }
            }

            int mask = forceMask;
            if (mask < 0)
            {
                int best = int.MaxValue;
                for (int m = 0; m < 8; m++)
                {
                    ApplyMask(mod, fn, m, size);
                    DrawFormat(mod, fn, levelM, m, size);
                    int p = Penalty(mod, size);
                    if (p < best) { best = p; mask = m; }
                    ApplyMask(mod, fn, m, size);
                }
            }
            ApplyMask(mod, fn, mask, size);
            DrawFormat(mod, fn, levelM, mask, size);
            return mod;
        }

        static void Set(bool[,] m, bool[,] f, int x, int y, bool dark) { m[y, x] = dark; f[y, x] = true; }

        static void Finder(bool[,] m, bool[,] f, int x, int y, int size)
        {
            for (int dy = -4; dy <= 4; dy++)
                for (int dx = -4; dx <= 4; dx++)
                {
                    int d = Math.Max(Math.Abs(dx), Math.Abs(dy));
                    int xx = x + dx, yy = y + dy;
                    if (xx >= 0 && xx < size && yy >= 0 && yy < size) Set(m, f, xx, yy, d != 2 && d != 4);
                }
        }

        public static int[] AlignPos(int ver)
        {
            if (ver == 1) return new int[0];
            int n = ver / 7 + 2;
            int step = (ver == 32) ? 26 : (ver * 4 + n * 2 + 1) / (n * 2 - 2) * 2;
            int[] r = new int[n];
            r[0] = 6;
            for (int i = n - 1, pos = ver * 4 + 10; i >= 1; i--, pos -= step) r[i] = pos;
            return r;
        }

        public static int FormatBits(bool levelM, int mask)
        {
            int data = ((levelM ? 0 : 1) << 3) | mask;
            int rem = data;
            for (int i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
            return ((data << 10) | rem) ^ 0x5412;
        }

        static void DrawFormat(bool[,] m, bool[,] f, bool levelM, int mask, int size)
        {
            int bits = FormatBits(levelM, mask);
            for (int i = 0; i <= 5; i++) Set(m, f, 8, i, Bit(bits, i));
            Set(m, f, 8, 7, Bit(bits, 6));
            Set(m, f, 8, 8, Bit(bits, 7));
            Set(m, f, 7, 8, Bit(bits, 8));
            for (int i = 9; i < 15; i++) Set(m, f, 14 - i, 8, Bit(bits, i));
            for (int i = 0; i < 8; i++) Set(m, f, size - 1 - i, 8, Bit(bits, i));
            for (int i = 8; i < 15; i++) Set(m, f, 8, size - 15 + i, Bit(bits, i));
            Set(m, f, 8, size - 8, true);
        }

        static bool Bit(int x, int i) { return ((x >> i) & 1) != 0; }

        public static byte[] Codewords(byte[] data, int ver, bool levelM)
        {
            int capBits = DataCodewords(ver, levelM) * 8;
            List<bool> bb = new List<bool>();
            Action<int, int> put = (val, len) => { for (int i = len - 1; i >= 0; i--) bb.Add(((val >> i) & 1) != 0); };
            put(4, 4);
            put(data.Length, ver < 10 ? 8 : 16);
            foreach (byte b in data) put(b, 8);
            put(0, Math.Min(4, capBits - bb.Count));
            put(0, (8 - bb.Count % 8) % 8);
            for (int pad = 0xEC; bb.Count < capBits; pad ^= 0xEC ^ 0x11) put(pad, 8);
            byte[] dat = new byte[bb.Count / 8];
            for (int i = 0; i < bb.Count; i++) if (bb[i]) dat[i >> 3] |= (byte)(1 << (7 - (i & 7)));

            int numBlocks = Blocks(ver, levelM), eccLen = EccPerBlock(ver, levelM);
            int raw = RawModules(ver) / 8;
            int numShort = numBlocks - raw % numBlocks;
            int shortLen = raw / numBlocks;
            byte[] div = RsDivisor(eccLen);
            List<byte[]> blocks = new List<byte[]>();
            for (int i = 0, k = 0; i < numBlocks; i++)
            {
                int datLen = shortLen - eccLen + (i < numShort ? 0 : 1);
                byte[] d = new byte[datLen];
                Array.Copy(dat, k, d, 0, datLen);
                k += datLen;
                byte[] ecc = RsRemainder(d, div);
                byte[] blk = new byte[shortLen + 1];
                int p = 0;
                foreach (byte b in d) blk[p++] = b;
                if (i < numShort) p++;   // the short blocks' gap, skipped when interleaving
                foreach (byte b in ecc) blk[p++] = b;
                blocks.Add(blk);
            }
            List<byte> result = new List<byte>();
            for (int i = 0; i < shortLen + 1; i++)
                for (int j = 0; j < blocks.Count; j++)
                    if (i != shortLen - eccLen || j >= numShort) result.Add(blocks[j][i]);
            return result.ToArray();
        }

        static byte Mul(int x, int y)
        {
            int z = 0;
            for (int i = 7; i >= 0; i--)
            {
                z = (z << 1) ^ ((z >> 7) * 0x11D);
                z ^= ((y >> i) & 1) * x;
            }
            return (byte)z;
        }

        public static byte[] RsDivisor(int degree)
        {
            byte[] r = new byte[degree];
            r[degree - 1] = 1;
            int root = 1;
            for (int i = 0; i < degree; i++)
            {
                for (int j = 0; j < r.Length; j++)
                {
                    r[j] = Mul(r[j], root);
                    if (j + 1 < r.Length) r[j] ^= r[j + 1];
                }
                root = Mul(root, 0x02);
            }
            return r;
        }

        public static byte[] RsRemainder(byte[] data, byte[] div)
        {
            byte[] r = new byte[div.Length];
            foreach (byte b in data)
            {
                int factor = b ^ r[0];
                Array.Copy(r, 1, r, 0, r.Length - 1);
                r[r.Length - 1] = 0;
                for (int i = 0; i < r.Length; i++) r[i] ^= Mul(div[i], factor);
            }
            return r;
        }

        static void ApplyMask(bool[,] m, bool[,] f, int mask, int size)
        {
            for (int y = 0; y < size; y++)
                for (int x = 0; x < size; x++)
                {
                    if (f[y, x]) continue;
                    bool inv;
                    switch (mask)
                    {
                        case 0: inv = (x + y) % 2 == 0; break;
                        case 1: inv = y % 2 == 0; break;
                        case 2: inv = x % 3 == 0; break;
                        case 3: inv = (x + y) % 3 == 0; break;
                        case 4: inv = (x / 3 + y / 2) % 2 == 0; break;
                        case 5: inv = x * y % 2 + x * y % 3 == 0; break;
                        case 6: inv = (x * y % 2 + x * y % 3) % 2 == 0; break;
                        default: inv = ((x + y) % 2 + x * y % 3) % 2 == 0; break;
                    }
                    if (inv) m[y, x] = !m[y, x];
                }
        }

        static int Penalty(bool[,] m, int size)
        {
            int p = 0;
            for (int pass = 0; pass < 2; pass++)
                for (int a = 0; a < size; a++)
                {
                    int run = 1;
                    for (int b = 1; b <= size; b++)
                    {
                        bool same = b < size && Get(m, pass, a, b) == Get(m, pass, a, b - 1);
                        if (same) run++;
                        else { if (run >= 5) p += 3 + (run - 5); run = 1; }
                    }
                    for (int b = 0; b + 11 <= size; b++)
                    {
                        bool f1 = true, f2 = true;
                        for (int q = 0; q < 11; q++)
                        {
                            bool v = Get(m, pass, a, b + q);
                            if (v != P1[q]) f1 = false;
                            if (v != P2[q]) f2 = false;
                        }
                        if (f1) p += 40;
                        if (f2) p += 40;
                    }
                }
            int dark = 0;
            for (int y = 0; y < size; y++)
                for (int x = 0; x < size; x++)
                {
                    if (m[y, x]) dark++;
                    if (x + 1 < size && y + 1 < size && m[y, x] == m[y, x + 1] && m[y, x] == m[y + 1, x] && m[y, x] == m[y + 1, x + 1]) p += 3;
                }
            int total = size * size;
            int kk = (Math.Abs(dark * 20 - total * 10) + total - 1) / total - 1;
            p += kk * 10;
            return p;
        }

        static readonly bool[] P1 = { true, false, true, true, true, false, true, false, false, false, false };
        static readonly bool[] P2 = { false, false, false, false, true, false, true, true, true, false, true };
        static bool Get(bool[,] m, int pass, int a, int b) { return pass == 0 ? m[a, b] : m[b, a]; }

        // Grey pixels (one per module, 4-module white border) for BitmapSource.Create with PixelFormats.Gray8.
        public static byte[] ToPixels(bool[,] m, int border)
        {
            int n = m.GetLength(0), w = n + 2 * border;
            byte[] px = new byte[w * w];
            for (int i = 0; i < px.Length; i++) px[i] = 255;
            for (int y = 0; y < n; y++)
                for (int x = 0; x < n; x++)
                    if (m[y, x]) px[(y + border) * w + x + border] = 0;
            return px;
        }
    }

    // The web server for the other devices: home network only, read-only, no admin rights or URL reservations
    // needed (a TcpListener, not HttpListener). Each request is handled on the thread pool, so several
    // devices can download at once. What happens is put in Events for the app to show.
    public class ShareServer
    {
        TcpListener listener;
        Thread thread;
        volatile bool running;
        readonly object gate = new object();
        string[] names = new string[0];
        string[] paths = new string[0];
        readonly HashSet<string> sessions = new HashSet<string>();
        readonly Dictionary<string, List<DateTime>> wrongTries = new Dictionary<string, List<DateTime>>();
        string pin = "";
        public volatile string Accent = "#4A5A70";
        public volatile string Title = "Quick LAN Share";
        public byte[] IconPng;
        public readonly ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
        public int Port { get; private set; }
        public bool Running { get { return running; } }

        public string Pin
        {
            get { lock (gate) return pin; }
            set { lock (gate) { if (pin != (value ?? "")) { pin = value ?? ""; sessions.Clear(); } } }
        }

        public void SetFolders(string[] folderNames, string[] folderPaths)
        {
            lock (gate)
            {
                names = (string[])folderNames.Clone();
                paths = new string[folderPaths.Length];
                for (int i = 0; i < folderPaths.Length; i++)
                {
                    string p = folderPaths[i];
                    try { p = Path.GetFullPath(p); } catch { /* deliberate: an odd path is kept as written */ }
                    paths[i] = p.TrimEnd('\\');
                    if (paths[i].Length == 2 && paths[i][1] == ':') paths[i] += "\\";   // a whole drive, such as D:\
                }
            }
        }

        public string Start(int port, bool thisPcOnly)
        {
            if (running) return null;
            try
            {
                listener = new TcpListener(thisPcOnly ? IPAddress.Loopback : IPAddress.Any, port);
                listener.Start();
            }
            catch (Exception e) { listener = null; return e.Message; }
            Port = port;
            lock (gate) { sessions.Clear(); wrongTries.Clear(); }
            running = true;
            thread = new Thread(Loop);
            thread.IsBackground = true;
            thread.Name = "Quick LAN Share";
            thread.Start();
            return null;
        }

        public void Stop()
        {
            running = false;
            try { if (listener != null) listener.Stop(); } catch { /* best effort: the listener may already be stopped */ }
            listener = null;
            lock (gate) sessions.Clear();
        }

        void Loop()
        {
            while (running)
            {
                try
                {
                    TcpClient c = listener.AcceptTcpClient();
                    ThreadPool.QueueUserWorkItem(Handle, c);
                }
                catch
                {
                    if (!running) break;
                    Thread.Sleep(50);
                }
            }
        }

        public static bool IsHomeNetwork(IPAddress a)
        {
            if (a.IsIPv4MappedToIPv6) a = a.MapToIPv4();
            if (IPAddress.IsLoopback(a)) return true;
            byte[] b = a.GetAddressBytes();
            if (a.AddressFamily == AddressFamily.InterNetworkV6) return a.IsIPv6LinkLocal || a.IsIPv6SiteLocal || (b[0] & 0xFE) == 0xFC;
            return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254);
        }

        static bool HostLooksRight(string host)
        {
            // Only an address or localhost, so a web site can't reach the page through a made-up name (DNS rebinding).
            if (string.IsNullOrEmpty(host)) return true;
            string h = host.Trim();
            if (h.StartsWith("["))
            {
                int end = h.IndexOf(']');
                if (end < 0) return false;
                h = h.Substring(1, end - 1);
            }
            else
            {
                int colon = h.LastIndexOf(':');
                if (colon > 0 && h.IndexOf(':') == colon) h = h.Substring(0, colon);
            }
            if (h.Equals("localhost", StringComparison.OrdinalIgnoreCase)) return true;
            IPAddress ip;
            return IPAddress.TryParse(h, out ip);
        }

        class Request
        {
            public string Method, RawPath, Query = "", Host, Range, Cookie, Ip;
            public byte[] Body = new byte[0];
        }

        void Handle(object o)
        {
            using (TcpClient c = (TcpClient)o)
            {
                try
                {
                    c.ReceiveTimeout = 10000;
                    c.SendTimeout = 60000;
                    IPEndPoint ep = (IPEndPoint)c.Client.RemoteEndPoint;
                    NetworkStream s = c.GetStream();
                    IPAddress addr = ep.Address.IsIPv4MappedToIPv6 ? ep.Address.MapToIPv4() : ep.Address;
                    if (!IsHomeNetwork(addr)) { SendText(s, 403, "Only devices on the same home network can open this page."); return; }

                    MemoryStream head = new MemoryStream();
                    int state = 0;
                    while (head.Length < 16384)
                    {
                        int b = s.ReadByte();
                        if (b < 0) return;
                        head.WriteByte((byte)b);
                        if ((state % 2 == 0 && b == '\r') || (state % 2 == 1 && b == '\n')) state++; else state = (b == '\r') ? 1 : 0;
                        if (state == 4) break;
                    }
                    if (state != 4) { SendText(s, 400, "Bad request"); return; }
                    string[] lines = Encoding.ASCII.GetString(head.ToArray()).Split(new[] { "\r\n" }, StringSplitOptions.None);
                    string[] first = lines[0].Split(' ');
                    if (first.Length < 2) { SendText(s, 400, "Bad request"); return; }
                    Request r = new Request();
                    r.Ip = addr.ToString();
                    r.Method = first[0].ToUpperInvariant();
                    r.RawPath = first[1];
                    int q = r.RawPath.IndexOf('?');
                    if (q >= 0) { r.Query = r.RawPath.Substring(q + 1); r.RawPath = r.RawPath.Substring(0, q); }
                    int length = 0;
                    for (int i = 1; i < lines.Length; i++)
                    {
                        int colon = lines[i].IndexOf(':');
                        if (colon <= 0) continue;
                        string name = lines[i].Substring(0, colon).Trim().ToLowerInvariant();
                        string value = lines[i].Substring(colon + 1).Trim();
                        if (name == "content-length") int.TryParse(value, out length);
                        else if (name == "host") r.Host = value;
                        else if (name == "range") r.Range = value;
                        else if (name == "cookie") r.Cookie = value;
                    }
                    if (!HostLooksRight(r.Host)) { SendText(s, 403, "Open the page by the PC's address."); return; }
                    if (length < 0 || length > 4096) { SendText(s, 413, "Too large"); return; }
                    if (length > 0)
                    {
                        r.Body = new byte[length];
                        int got = 0;
                        while (got < length) { int n = s.Read(r.Body, got, length - got); if (n <= 0) break; got += n; }
                    }
                    Route(s, r);
                }
                catch { /* deliberate: the browser hung up mid-request, so there is nothing to answer */ }
            }
        }

        void Route(NetworkStream s, Request r)
        {
            bool head = r.Method == "HEAD";
            if (r.Method != "GET" && !head && r.Method != "POST") { SendText(s, 405, "Only reading is allowed."); return; }
            if (r.RawPath == "/icon.png" || r.RawPath == "/favicon.ico")
            {
                byte[] ic = IconPng;
                if (ic == null) SendText(s, 404, "Not found"); else SendBytes(s, 200, "image/png", ic, head, "Cache-Control: max-age=86400\r\n");
                return;
            }
            string currentPin = Pin;
            bool signedIn = currentPin.Length == 0 || HasSession(r.Cookie);
            if (r.RawPath == "/login")
            {
                if (r.Method == "POST") { Login(s, r, currentPin); return; }
                SendHtml(s, 200, LoginPage(GetQueryValue(r.Query, "to"), ""), head, null);
                return;
            }
            if (r.Method == "POST") { SendText(s, 405, "Only reading is allowed."); return; }
            if (!signedIn) { SendHtml(s, 200, LoginPage(r.RawPath + (r.Query.Length > 0 ? "?" + r.Query : ""), ""), head, null); return; }

            if (r.RawPath == "/" || r.RawPath == "/index.html")
            {
                Events.Enqueue("page|" + r.Ip + "|/");
                SendHtml(s, 200, RootPage(), head, null);
                return;
            }
            if (!r.RawPath.StartsWith("/f/")) { SendText(s, 404, "Not found"); return; }

            // /f/<shared folder name>/<path inside it>
            string[] raw = r.RawPath.Substring(3).Split('/');
            List<string> segs = new List<string>();
            for (int i = 0; i < raw.Length; i++)
            {
                if (raw[i].Length == 0 && i == raw.Length - 1) continue;   // a / at the end
                string seg;
                try { seg = Uri.UnescapeDataString(raw[i]); } catch { SendText(s, 400, "Bad request"); return; }
                segs.Add(seg);
            }
            if (segs.Count == 0) { Redirect(s, "/"); return; }
            int idx = -1; string root = null; string shareName = null;
            lock (gate)
            {
                for (int i = 0; i < names.Length; i++)
                    if (string.Equals(names[i], segs[0], StringComparison.OrdinalIgnoreCase)) { idx = i; root = paths[i]; shareName = names[i]; break; }
            }
            if (idx < 0) { SendText(s, 404, "That folder isn't shared (any more)."); return; }
            segs.RemoveAt(0);
            string full = Resolve(root, segs);
            if (full == null) { SendText(s, 404, "Not found"); return; }
            string rel = string.Join("/", segs.ToArray());
            if (Directory.Exists(full))
            {
                if (!r.RawPath.EndsWith("/")) { Redirect(s, r.RawPath + "/"); return; }
                Events.Enqueue("page|" + r.Ip + "|" + shareName + "/" + rel);
                SendHtml(s, 200, FolderPage(shareName, segs, full), head, null);
                return;
            }
            if (File.Exists(full)) { SendFile(s, r, full, shareName + "/" + rel, head); return; }
            SendText(s, 404, "Not found");
        }

        bool HasSession(string cookie)
        {
            if (string.IsNullOrEmpty(cookie)) return false;
            foreach (string part in cookie.Split(';'))
            {
                string p = part.Trim();
                if (p.StartsWith("qls=")) { lock (gate) { if (sessions.Contains(p.Substring(4))) return true; } }
            }
            return false;
        }

        static string GetQueryValue(string query, string key)
        {
            if (string.IsNullOrEmpty(query)) return "";
            foreach (string pair in query.Split('&'))
            {
                int eq = pair.IndexOf('=');
                string k = eq < 0 ? pair : pair.Substring(0, eq);
                if (k != key) continue;
                string v = eq < 0 ? "" : pair.Substring(eq + 1);
                try { return Uri.UnescapeDataString(v.Replace('+', ' ')); } catch { return ""; }
            }
            return "";
        }

        static string SafeTarget(string to)
        {
            // Only a path on this page, never another site.
            if (string.IsNullOrEmpty(to) || !to.StartsWith("/") || to.StartsWith("//") || to.StartsWith("/\\") || to.StartsWith("/login")) return "/";
            return to;
        }

        void Login(NetworkStream s, Request r, string currentPin)
        {
            string body = Encoding.UTF8.GetString(r.Body);
            string given = GetQueryValue(body, "pin").Trim();
            string to = SafeTarget(GetQueryValue(body, "to"));
            DateTime now = DateTime.Now;
            lock (gate)
            {
                List<DateTime> tries;
                if (!wrongTries.TryGetValue(r.Ip, out tries)) { tries = new List<DateTime>(); wrongTries[r.Ip] = tries; }
                tries.RemoveAll(t => (now - t).TotalMinutes > 10);
                if (tries.Count >= 5) { SendHtml(s, 200, LoginPage(to, "Too many wrong PINs. Wait ten minutes and try again."), false, null); return; }
                if (currentPin.Length == 0 || given == currentPin)
                {
                    string token = Guid.NewGuid().ToString("N");
                    sessions.Add(token);
                    tries.Clear();
                    Events.Enqueue("pin-ok|" + r.Ip + "|");
                    SendRaw(s, 303, "See Other", "text/plain", new byte[0], false, "Location: " + to + "\r\nSet-Cookie: qls=" + token + "; Path=/; HttpOnly; SameSite=Strict\r\n");
                    return;
                }
                tries.Add(now);
            }
            Events.Enqueue("pin-wrong|" + r.Ip + "|");
            SendHtml(s, 200, LoginPage(to, "That PIN isn't right. Try again."), false, null);
        }

        static bool IsHidden(FileSystemInfo i)
        {
            try { return (i.Attributes & (FileAttributes.Hidden | FileAttributes.System)) != 0; } catch { return true; }
        }

        static string Resolve(string root, List<string> segs)
        {
            // The real path for the parts of a link, or null if it would leave the shared folder or meets a hidden file.
            char[] bad = Path.GetInvalidFileNameChars();
            string cur = root;
            foreach (string seg in segs)
            {
                if (seg.Length == 0 || seg == "." || seg == ".." || seg.IndexOfAny(bad) >= 0 || seg.EndsWith(".") || seg.EndsWith(" ")) return null;
                cur = Path.Combine(cur, seg);
                FileSystemInfo fi = Directory.Exists(cur) ? (FileSystemInfo)new DirectoryInfo(cur) : new FileInfo(cur);
                if (!fi.Exists || IsHidden(fi)) return null;
            }
            string full;
            try { full = Path.GetFullPath(cur); } catch { return null; }
            string r = root.EndsWith("\\") ? root : root + "\\";
            if (!string.Equals(full, root, StringComparison.OrdinalIgnoreCase) && !full.StartsWith(r, StringComparison.OrdinalIgnoreCase)) return null;
            return full;
        }

        // ---- Pages --------------------------------------------------------------------------

        static string H(string t) { return WebUtility.HtmlEncode(t ?? ""); }

        static string Link(IEnumerable<string> parts)
        {
            StringBuilder b = new StringBuilder("/f");
            foreach (string p in parts) b.Append('/').Append(Uri.EscapeDataString(p));
            return b.ToString();
        }

        public static string Size(long n)
        {
            if (n < 1024) return n + " bytes";
            string[] u = { "KB", "MB", "GB", "TB" };
            double v = n; int i = -1;
            do { v /= 1024; i++; } while (v >= 1024 && i < u.Length - 1);
            return v.ToString(v < 10 ? "0.0" : "0", System.Globalization.CultureInfo.InvariantCulture) + " " + u[i];
        }

        string Shell(string title, string crumbs, string body)
        {
            string a = Accent;
            return "<!DOCTYPE html><html lang=\"en-GB\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" +
                "<meta name=\"referrer\" content=\"no-referrer\"><title>" + H(title) + "</title><link rel=\"icon\" href=\"/icon.png\"><link rel=\"apple-touch-icon\" href=\"/icon.png\">" +
                "<style>:root{--a:" + a + ";--bg:#f4f5f8;--card:#fff;--ink:#1b1f27;--soft:#5a6170;--line:#d9dcE4}" +
                "@media (prefers-color-scheme:dark){:root{--bg:#121418;--card:#1a1d23;--ink:#e6e9ef;--soft:#9aa2b1;--line:#2c313a}}" +
                "*{box-sizing:border-box}[hidden]{display:none!important}body{margin:0;font-family:system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;background:var(--bg);color:var(--ink);font-size:16px}" +
                "header{background:var(--a);color:#fff;padding:14px 16px;display:flex;align-items:center;gap:12px;position:sticky;top:0;z-index:2}" +
                "header img{width:34px;height:34px;border-radius:8px}header h1{font-size:19px;margin:0;font-weight:600}" +
                "nav{padding:10px 16px 0;font-size:14px;color:var(--soft);overflow-wrap:anywhere}nav a{color:var(--a)}" +
                "@media (prefers-color-scheme:dark){nav a,.dl,.ic:not(.dir){color:color-mix(in srgb,var(--a) 55%,#fff)}}" +
                "main{padding:10px 12px 40px;max-width:960px;margin:0 auto}" +
                ".tools{display:flex;gap:8px;flex-wrap:wrap;margin:6px 4px 10px}.tools input{flex:1;min-width:160px;padding:10px 12px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:var(--ink);font-size:16px}" +
                ".tools button{padding:9px 12px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:var(--ink);font-size:14px}.tools button.on{background:var(--a);color:#fff;border-color:var(--a)}" +
                ".list{background:var(--card);border:1px solid var(--line);border-radius:12px;overflow:hidden}" +
                ".row{display:flex;align-items:center;gap:12px;padding:11px 14px;border-top:1px solid var(--line)}.row:first-child{border-top:0}" +
                ".ic{flex:none;width:42px;height:42px;border-radius:9px;background:color-mix(in srgb,var(--a) 14%,var(--card));color:var(--a);display:flex;align-items:center;justify-content:center;font-size:11px;font-weight:700;letter-spacing:.3px}" +
                ".ic.dir{background:var(--a);color:#fff;font-size:20px}.name{flex:1;min-width:0}.name a{color:var(--ink);text-decoration:none;font-weight:500;overflow-wrap:anywhere}" +
                ".meta{font-size:13px;color:var(--soft);margin-top:2px}.dl{flex:none;padding:8px 12px;border-radius:9px;border:1px solid var(--line);color:var(--a);text-decoration:none;font-size:14px;font-weight:600}" +
                ".empty{padding:24px;text-align:center;color:var(--soft)}.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:8px}" +
                ".grid a{display:block;aspect-ratio:1;border-radius:10px;overflow:hidden;background:var(--card);border:1px solid var(--line)}.grid img{width:100%;height:100%;object-fit:cover;display:block}" +
                ".pin{max-width:360px;margin:40px auto;background:var(--card);border:1px solid var(--line);border-radius:14px;padding:22px}.pin input{width:100%;font-size:26px;letter-spacing:6px;text-align:center;padding:10px;border-radius:10px;border:1px solid var(--line);background:var(--bg);color:var(--ink)}" +
                ".pin button{width:100%;margin-top:12px;padding:12px;font-size:17px;border:0;border-radius:10px;background:var(--a);color:#fff}.msg{color:#c0392b;margin:10px 0 0}" +
                "footer{text-align:center;color:var(--soft);font-size:12px;padding:16px}</style></head><body>" +
                "<header><img src=\"/icon.png\" alt=\"\"><h1>" + H(title) + "</h1></header>" + (crumbs ?? "") + "<main>" + body + "</main>" +
                "<footer>" + H(Title) + " · read-only: nothing on the PC can be changed from here</footer></body></html>";
        }

        string LoginPage(string to, string message)
        {
            string body = "<form class=\"pin\" method=\"post\" action=\"/login\"><p>Type the PIN shown in " + H(Title) + " on the PC.</p>" +
                "<input name=\"pin\" type=\"password\" inputmode=\"numeric\" autocomplete=\"off\" autofocus>" +
                "<input type=\"hidden\" name=\"to\" value=\"" + H(SafeTarget(to)) + "\"><button type=\"submit\">Open</button>" +
                (message.Length > 0 ? "<p class=\"msg\">" + H(message) + "</p>" : "") + "</form>";
            return Shell(Title, null, body);
        }

        string RootPage()
        {
            string[] n, p;
            lock (gate) { n = (string[])names.Clone(); p = (string[])paths.Clone(); }
            StringBuilder b = new StringBuilder("<div class=\"list\">");
            for (int i = 0; i < n.Length; i++)
            {
                string href = Link(new[] { n[i] }) + "/";
                string meta = Directory.Exists(p[i]) ? "Shared folder" : "Not there at the moment";
                b.Append("<div class=\"row\"><div class=\"ic dir\">&#128193;</div><div class=\"name\"><a href=\"").Append(H(href)).Append("\">").Append(H(n[i]))
                 .Append("</a><div class=\"meta\">").Append(meta).Append("</div></div></div>");
            }
            if (n.Length == 0) b.Append("<div class=\"empty\">Nothing is shared at the moment.</div>");
            b.Append("</div>");
            return Shell(Title, null, b.ToString());
        }

        static readonly HashSet<string> Pictures = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp" };

        string FolderPage(string shareName, List<string> segs, string full)
        {
            List<string> parts = new List<string>();
            parts.Add(shareName); parts.AddRange(segs);
            StringBuilder crumbs = new StringBuilder("<nav><a href=\"/\">All shared folders</a>");
            for (int i = 0; i < parts.Count; i++)
            {
                crumbs.Append(" / ");
                if (i == parts.Count - 1) crumbs.Append(H(parts[i]));
                else crumbs.Append("<a href=\"").Append(H(Link(parts.GetRange(0, i + 1)) + "/")).Append("\">").Append(H(parts[i])).Append("</a>");
            }
            crumbs.Append("</nav>");

            DirectoryInfo d = new DirectoryInfo(full);
            List<DirectoryInfo> dirs = new List<DirectoryInfo>();
            List<FileInfo> files = new List<FileInfo>();
            try
            {
                foreach (DirectoryInfo x in d.GetDirectories()) if (!IsHidden(x)) dirs.Add(x);
                foreach (FileInfo x in d.GetFiles()) if (!IsHidden(x)) files.Add(x);
            }
            catch (Exception e) { return Shell(parts[parts.Count - 1], crumbs.ToString(), "<div class=\"list\"><div class=\"empty\">This folder can't be read: " + H(e.Message) + "</div></div>"); }
            dirs.Sort((x, y) => string.Compare(x.Name, y.Name, StringComparison.CurrentCultureIgnoreCase));
            files.Sort((x, y) => string.Compare(x.Name, y.Name, StringComparison.CurrentCultureIgnoreCase));

            StringBuilder b = new StringBuilder();
            int pics = 0;
            foreach (FileInfo f in files) if (Pictures.Contains(f.Extension)) pics++;
            b.Append("<div class=\"tools\"><input id=\"q\" type=\"search\" placeholder=\"Find in this folder\" autocomplete=\"off\">")
             .Append("<button id=\"byName\" class=\"on\" type=\"button\">A-Z</button><button id=\"byDate\" type=\"button\">Newest</button><button id=\"bySize\" type=\"button\">Biggest</button>");
            if (pics > 0) b.Append("<button id=\"tiles\" type=\"button\">Pictures (" + pics + ")</button>");
            b.Append("</div><div class=\"list\" id=\"list\">");
            foreach (DirectoryInfo x in dirs)
            {
                List<string> lp = new List<string>(parts); lp.Add(x.Name);
                b.Append("<div class=\"row\" data-n=\"").Append(H(x.Name.ToLowerInvariant())).Append("\" data-d=\"").Append(x.LastWriteTime.Ticks).Append("\" data-s=\"-1\"><div class=\"ic dir\">&#128193;</div><div class=\"name\"><a href=\"")
                 .Append(H(Link(lp) + "/")).Append("\">").Append(H(x.Name)).Append("</a><div class=\"meta\">Folder</div></div></div>");
            }
            foreach (FileInfo x in files)
            {
                List<string> lp = new List<string>(parts); lp.Add(x.Name);
                string href = Link(lp);
                string ext = x.Extension.TrimStart('.').ToUpperInvariant();
                if (ext.Length > 4) ext = ext.Substring(0, 4);
                b.Append("<div class=\"row\" data-n=\"").Append(H(x.Name.ToLowerInvariant())).Append("\" data-d=\"").Append(x.LastWriteTime.Ticks).Append("\" data-s=\"").Append(x.Length)
                 .Append("\"><div class=\"ic\">").Append(H(ext.Length > 0 ? ext : "FILE")).Append("</div><div class=\"name\"><a href=\"").Append(H(href)).Append("\">").Append(H(x.Name))
                 .Append("</a><div class=\"meta\">").Append(Size(x.Length)).Append(" · ").Append(x.LastWriteTime.ToString("d MMM yyyy", System.Globalization.CultureInfo.GetCultureInfo("en-GB")))
                 .Append("</div></div><a class=\"dl\" href=\"").Append(H(href + "?dl=1")).Append("\" download>Download</a></div>");
            }
            if (dirs.Count + files.Count == 0) b.Append("<div class=\"empty\">This folder is empty.</div>");
            b.Append("</div>");
            if (pics > 0)
            {
                b.Append("<div class=\"grid\" id=\"grid\" hidden>");
                foreach (FileInfo x in files)
                {
                    if (!Pictures.Contains(x.Extension)) continue;
                    List<string> lp = new List<string>(parts); lp.Add(x.Name);
                    string href = H(Link(lp));
                    b.Append("<a href=\"").Append(href).Append("\" data-n=\"").Append(H(x.Name.ToLowerInvariant())).Append("\"><img loading=\"lazy\" src=\"").Append(href).Append("\" alt=\"").Append(H(x.Name)).Append("\"></a>");
                }
                b.Append("</div>");
            }
            b.Append("<script>(function(){var q=document.getElementById('q'),l=document.getElementById('list'),g=document.getElementById('grid'),t=document.getElementById('tiles');" +
                "function rows(){return Array.prototype.slice.call(l.querySelectorAll('.row'));}" +
                "q.addEventListener('input',function(){var v=q.value.toLowerCase();rows().forEach(function(r){r.style.display=r.getAttribute('data-n').indexOf(v)<0?'none':'';});" +
                "if(g){Array.prototype.forEach.call(g.children,function(a){a.style.display=a.getAttribute('data-n').indexOf(v)<0?'none':'';});}});" +
                "function sortBy(k,btn){var r=rows();r.sort(function(a,b){var da=a.getAttribute('data-s')=='-1',db=b.getAttribute('data-s')=='-1';if(da!=db)return da?-1:1;" +
                "if(k=='n')return a.getAttribute('data-n').localeCompare(b.getAttribute('data-n'));return Number(b.getAttribute('data-'+k))-Number(a.getAttribute('data-'+k));});" +
                "r.forEach(function(x){l.appendChild(x);});['byName','byDate','bySize'].forEach(function(id){document.getElementById(id).className=id==btn?'on':'';});}" +
                "document.getElementById('byName').onclick=function(){sortBy('n','byName');};document.getElementById('byDate').onclick=function(){sortBy('d','byDate');};" +
                "document.getElementById('bySize').onclick=function(){sortBy('s','bySize');};" +
                "if(t){t.onclick=function(){var on=g.hidden;g.hidden=!on;l.hidden=on;t.className=on?'on':'';};}})();</script>");
            return Shell(parts[parts.Count - 1], crumbs.ToString(), b.ToString());
        }

        // ---- Files ---------------------------------------------------------------------------

        static readonly Dictionary<string, string> Types = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            { ".jpg", "image/jpeg" }, { ".jpeg", "image/jpeg" }, { ".png", "image/png" }, { ".gif", "image/gif" }, { ".webp", "image/webp" }, { ".bmp", "image/bmp" },
            { ".heic", "image/heic" }, { ".svg", "image/svg+xml" }, { ".mp4", "video/mp4" }, { ".m4v", "video/mp4" }, { ".mov", "video/quicktime" }, { ".webm", "video/webm" },
            { ".mkv", "video/x-matroska" }, { ".avi", "video/x-msvideo" }, { ".mp3", "audio/mpeg" }, { ".m4a", "audio/mp4" }, { ".aac", "audio/aac" }, { ".wav", "audio/wav" },
            { ".flac", "audio/flac" }, { ".ogg", "audio/ogg" }, { ".opus", "audio/ogg" }, { ".pdf", "application/pdf" }, { ".txt", "text/plain; charset=utf-8" },
            { ".epub", "application/epub+zip" }, { ".zip", "application/zip" }, { ".apk", "application/vnd.android.package-archive" }
        };

        static string ContentDisposition(string kind, string name)
        {
            StringBuilder ascii = new StringBuilder();
            foreach (char ch in name) ascii.Append(ch >= 32 && ch < 127 && ch != '"' && ch != '\\' ? ch : '_');
            return "Content-Disposition: " + kind + "; filename=\"" + ascii + "\"; filename*=UTF-8''" + Uri.EscapeDataString(name) + "\r\n";
        }

        void SendFile(NetworkStream s, Request r, string full, string shown, bool head)
        {
            FileInfo fi = new FileInfo(full);
            long total = fi.Length;
            string type;
            if (!Types.TryGetValue(fi.Extension, out type)) type = "application/octet-stream";
            bool download = GetQueryValue(r.Query, "dl") == "1";
            // SVG and HTML-like files are only ever downloaded, never shown, so a file can't run script in the page.
            if (type == "image/svg+xml") download = true;
            long start = 0, end = total - 1;
            bool partial = false;
            if (!string.IsNullOrEmpty(r.Range) && r.Range.StartsWith("bytes=") && r.Range.IndexOf(',') < 0)
            {
                string spec = r.Range.Substring(6);
                int dash = spec.IndexOf('-');
                long a, b;
                if (dash == 0 && long.TryParse(spec.Substring(1), out b)) { start = Math.Max(0, total - b); partial = true; }
                else if (dash > 0 && long.TryParse(spec.Substring(0, dash), out a))
                {
                    start = a; partial = true;
                    if (dash < spec.Length - 1 && long.TryParse(spec.Substring(dash + 1), out b)) end = Math.Min(b, total - 1);
                }
                if (partial && (start >= total || start > end))
                {
                    SendRaw(s, 416, "Range Not Satisfiable", "text/plain", new byte[0], false, "Content-Range: bytes */" + total + "\r\n");
                    return;
                }
            }
            long count = total == 0 ? 0 : end - start + 1;
            string extra = "Accept-Ranges: bytes\r\nLast-Modified: " + fi.LastWriteTimeUtc.ToString("R") + "\r\n" + ContentDisposition(download ? "attachment" : "inline", fi.Name) +
                (partial ? "Content-Range: bytes " + start + "-" + end + "/" + total + "\r\n" : "");
            string h = "HTTP/1.1 " + (partial ? "206 Partial Content" : "200 OK") + "\r\nContent-Type: " + type + "\r\nContent-Length: " + count + "\r\n" + extra +
                       "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n";
            byte[] hb = Encoding.ASCII.GetBytes(h);
            s.Write(hb, 0, hb.Length);
            if (head || count == 0) { s.Flush(); return; }
            bool logIt = start == 0;
            long sent = 0;
            try
            {
                using (FileStream fs = new FileStream(full, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 65536))
                {
                    fs.Seek(start, SeekOrigin.Begin);
                    byte[] buf = new byte[65536];
                    while (sent < count && running)
                    {
                        int n = fs.Read(buf, 0, (int)Math.Min(buf.Length, count - sent));
                        if (n <= 0) break;
                        s.Write(buf, 0, n);
                        sent += n;
                    }
                }
                s.Flush();
            }
            finally
            {
                if (logIt) Events.Enqueue("file|" + r.Ip + "|" + shown + "|" + sent + "|" + total + "|" + (partial ? "part" : "whole"));
            }
        }

        // ---- Plain answers -------------------------------------------------------------------

        void Redirect(NetworkStream s, string to) { SendRaw(s, 301, "Moved Permanently", "text/plain", new byte[0], false, "Location: " + to + "\r\n"); }

        static void SendText(NetworkStream s, int code, string text) { SendRaw(s, code, Reason(code), "text/plain; charset=utf-8", Encoding.UTF8.GetBytes(text ?? ""), false, null); }

        static void SendHtml(NetworkStream s, int code, string html, bool head, string extra) { SendRaw(s, code, Reason(code), "text/html; charset=utf-8", Encoding.UTF8.GetBytes(html), head, extra); }

        static void SendBytes(NetworkStream s, int code, string type, byte[] body, bool head, string extra) { SendRaw(s, code, Reason(code), type, body, head, extra); }

        static string Reason(int code)
        {
            switch (code)
            {
                case 200: return "OK";
                case 400: return "Bad Request";
                case 403: return "Forbidden";
                case 404: return "Not Found";
                case 405: return "Method Not Allowed";
                case 413: return "Payload Too Large";
                default: return "Error";
            }
        }

        static void SendRaw(NetworkStream s, int code, string reason, string type, byte[] body, bool head, string extra)
        {
            string h = "HTTP/1.1 " + code + " " + reason + "\r\nContent-Type: " + type + "\r\nContent-Length: " + body.Length + "\r\n" + (extra ?? "") +
                       "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\nConnection: close\r\n\r\n";
            byte[] hb = Encoding.ASCII.GetBytes(h);
            s.Write(hb, 0, hb.Length);
            if (!head && body.Length > 0) s.Write(body, 0, body.Length);
            s.Flush();
        }
    }
}
'@
if (-not ('QuickLanShare.ShareServer' -as [type])) { Add-Type -TypeDefinition $script:HelperCode }
#endregion HELPERS-CS

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('QlsDwm' -as [type])) { Add-Type -Namespace '' -Name 'QlsDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][QlsDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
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
$script:AppIcon = Get-AssetImage 'Quick-LAN-Share.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, round choice buttons, drop-down lists, list rows, menus and the calendar.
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
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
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
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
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
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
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
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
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
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Accent}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="MiniList" TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="Background" Value="{Field}"/><Setter Property="Padding" Value="3"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBox">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ScrollViewer Focusable="False" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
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
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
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
$script:QrCredit = 'QR codes are made on this PC by a small encoder after Project Nayuki''s QR Code generator library (MIT licence, see THIRD-PARTY-NOTICES.md).'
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
    <TextBlock x:Name="AboutQr" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Quick-LAN-Share.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and the activity log: $script:DataDir"
    $w.FindName('AboutQr').Text           = $script:QrCredit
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
Quick LAN Share lets the phones, tablets and other computers on your home network get files from this PC. Pick the folders to share and press Start sharing. On a phone or tablet, scan the QR code with the camera; on a computer, type the address into the web browser, and a simple page of the folders opens. Tap a file to open it (pictures, videos, music and PDFs open on the phone) or press Download to save it.
Nothing needs installing on the other device, and nothing is uploaded to the internet: the files go straight from the PC to the device over your home network.
## What's shared
Only the folders on the Shared folders list, and everything in them, including folders inside them. Hidden and system files are left out. Sharing is read-only: nothing on the PC can be changed, added or deleted from the page.
- Add folder... adds one; Remove folder takes the selected one off the list (the folder itself isn't touched).
- Name on the page is what the other devices see, so a folder can be shown as "Holiday photos" instead of its real name.
- Open folder opens the selected folder in File Explorer.
## Who can open the page
Only devices on your home network: the PC doesn't answer anything from the internet.
- Ask for a PIN on the other device adds a PIN that has to be typed on the other device first (once per visit). Type your own PIN of 4 to 8 digits, or press New PIN for a random 4-digit one. After five wrong PINs a device has to wait ten minutes.
- Sharing stops when you press Stop sharing or close the app. Stop by itself stops it after the time you pick.

=== On the other device
## The page on the other device
- Find in this folder narrows the list as you type.
- A-Z, Newest and Biggest sort it. In folders with pictures, Pictures shows them as tiles.
- Videos and music play in the device's web browser and can be skipped through.
- Download saves the file to the device's Downloads folder.
## The page won't open?
The phone, tablet or computer must be on the same home network as this PC (not on mobile data, and not on a guest Wi-Fi). A VPN on either one can also keep it out.
- The first time you share, Windows may ask whether Windows PowerShell can use the network: tick Private networks and press Allow.
- Windows only lets other devices in on networks it calls Private. The Network line shows what Windows calls yours; if it says Public, change it in Settings > Network & internet > (your Wi-Fi or Ethernet) > Network profile type > Private network.
- Let devices through the firewall adds a Windows Firewall rule for the port on private networks (Windows asks for permission once). It's only needed if the page still doesn't open.
- If another security program runs the firewall instead of Windows (ESET, Norton, Bitdefender, Kaspersky and others), the Windows rule does nothing: add a rule in that program instead that allows incoming TCP on the port shown under Options (8090 to start with), ideally only from your local network. In ESET: press F5 for Advanced setup, then Network access protection > Firewall > Rules > Edit > Add.
- The page's address uses the PC's address on your network. If you have more than one network (such as Wi-Fi and a cable, or a VPN), pick the right one in the Address box. Copy address copies the page's address, so you can paste it into a message or another device.

=== More
## Activity
The Activity list shows which device opened the page and what it downloaded. Downloads are also kept in activity.log. Clear list empties the Activity list on the screen; activity.log is kept.
## Settings
Settings has this app's own look (Light, Dark or the same as Windows; used from the next start). Everything else is on the main window and is saved as you change it.
## Where your settings are kept
%APPDATA%\Quick LAN Share holds settings.json (the folder list, port, PIN and options), activity.log and the app's log. About shows the full path.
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

$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="520" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="This app's look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts. The page on the other devices follows each device's own light or dark setting." Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,10,0,0"/>
    <DockPanel Margin="0,18,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnClose" Content="Close" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    <# Settings: stays open after Save (house rule); Close shuts it. #>
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnClose') { $f[$n] = $w.FindName($n) }
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'System' { $f.StSystem.IsChecked = $true } default { $f.StLight.IsChecked = $true } }
    foreach ($b in $f.StLight, $f.StDark, $f.StSystem) { $b.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnClose.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StSystem.IsChecked) { 'System' } else { 'Light' }
            Save-AppSetting
            $f.StMessage.Foreground = Get-Brush 'Good'
            $f.StMessage.Text = if ($script:Settings.Look -ne $script:StartLook) { 'Saved. The new look is used the next time the app starts.' } else { 'Saved.' }
        })
    [void]$w.ShowDialog()
}

#region SHARING
# ---------------------------------------------------------------------------
#  The PC's address, the network, the firewall, the QR code and the server
# ---------------------------------------------------------------------------
function Get-LanAddress {
    <# This PC's IPv4 addresses on the home network: the one with a gateway (the router) first. #>
    $list = New-Object System.Collections.ArrayList
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
        $p = $nic.GetIPProperties()
        $gw = @($p.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' }).Count -gt 0
        foreach ($u in $p.UnicastAddresses) {
            if ($u.Address.AddressFamily -ne 'InterNetwork') { continue }
            if (-not [QuickLanShare.ShareServer]::IsHomeNetwork($u.Address) -or $u.Address.ToString().StartsWith('169.254.')) { continue }
            [void]$list.Add([pscustomobject]@{ Address = $u.Address.ToString(); Name = $nic.Name; Gateway = $gw })
        }
    }
    return @($list | Sort-Object @{ Expression = { -not $_.Gateway } }, Name)
}

function Get-NetworkLine {
    <# What Windows calls the network (Private or Public), for the Options card. #>
    try {
        $p = @(Get-NetConnectionProfile -ErrorAction Stop)
        if (-not $p.Count) { return @{ Text = 'No network connection.'; Tone = 'Bad' } }
        $pub = @($p | Where-Object { $_.NetworkCategory -eq 'Public' })
        $names = ($p | ForEach-Object { "$($_.Name) ($($_.NetworkCategory))" }) -join ', '
        if ($pub.Count) { return @{ Text = "Network: $names. Windows keeps other devices out on Public networks: see Help."; Tone = 'Warn' } }
        return @{ Text = "Network: $names."; Tone = 'Soft' }
    } catch { return @{ Text = "Network: couldn't be read."; Tone = 'Soft' } }
}

function Get-FirewallRuleName([int]$Port) { return "Quick LAN Share (port $Port)" }

function Test-FirewallRule([int]$Port) {
    try { return [bool](Get-NetFirewallRule -DisplayName (Get-FirewallRuleName $Port) -ErrorAction Stop | Where-Object { $_.Enabled -eq 'True' }) } catch { return $false }  # deliberate: no rule by that name (the usual case) means not open
}

function Add-FirewallRule([int]$Port) {
    <# One UAC prompt: a rule that lets devices on private networks reach this port. #>
    $name = Get-FirewallRuleName $Port
    $cmd = "New-NetFirewallRule -DisplayName '$name' -Description 'Lets phones, tablets and computers on the home network open the Quick LAN Share page.' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -Profile Private,Domain | Out-Null"
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    try {
        $p = Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-Command', $cmd) -Verb RunAs -WindowStyle Hidden -PassThru
        [void]$p.WaitForExit(30000)
    } catch { return "The firewall rule wasn't added: $($_.Exception.Message)" }
    if (Test-FirewallRule $Port) { return '' }
    return "The firewall rule wasn't added."
}

function New-QrImage {
    <# A QR code as a WPF image (one pixel per module: show it with NearestNeighbor scaling), or $null. #>
    param([string]$Text)
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($Text)
    $m = [QuickLanShare.Qr]::Encode($bytes, $true, 10)
    if (-not $m) { return $null }
    $border = 3
    $px = [QuickLanShare.Qr]::ToPixels($m, $border)
    $w = $m.GetLength(0) + 2 * $border
    $bmp = [Windows.Media.Imaging.BitmapSource]::Create($w, $w, 96, 96, [Windows.Media.PixelFormats]::Gray8, $null, $px, $w)
    $bmp.Freeze()
    return $bmp
}

$script:Server = New-Object QuickLanShare.ShareServer
$script:Server.Title = $script:AppName
$script:Server.Accent = $script:AccentColour
try { $script:Server.IconPng = [IO.File]::ReadAllBytes((Join-Path $script:AssetsDir 'Quick-LAN-Share.png')) } catch { Write-Verbose 'no icon for the page' }
$script:SharingSince = $null
$script:SeenDevices = @{}

function Get-Port {
    $p = 0
    if ([int]::TryParse("$($script:Settings.Port)".Trim(), [ref]$p) -and $p -ge 1024 -and $p -le 65535) { return $p }
    return 0
}

function Update-ServerFolders {
    <# Hands the folder list and PIN to the server (it uses them straight away, even while sharing). #>
    $f = @($script:Settings.Folders)
    $script:Server.SetFolders([string[]]@($f | ForEach-Object { $_.Name }), [string[]]@($f | ForEach-Object { $_.Path }))
    $script:Server.Pin = if ($script:Settings.UsePin -eq 'True' -and $script:Settings.Pin -match '^\d{4,8}$') { $script:Settings.Pin } else { '' }
}

function Start-Sharing {
    $port = Get-Port
    if (-not $port) { Set-Status 'Type a port from 1024 to 65535 (8090 is fine).' 'Bad'; return }
    if (-not @($script:Settings.Folders).Count) { Set-Status 'Add a folder to share first.' 'Bad'; return }
    if ($script:Settings.UsePin -eq 'True' -and $script:Settings.Pin -notmatch '^\d{4,8}$') { Set-Status 'The PIN must be 4 to 8 digits (or untick Ask for a PIN).' 'Bad'; return }
    Update-ServerFolders
    $err = $script:Server.Start($port, [bool]$env:QLS_THIS_PC_ONLY)
    if ($err) {
        Write-AppLog "Couldn't start on port ${port}: $err"
        $hint = if ($err -match 'only one usage|in use|normally permitted') { " Something else is using port ${port}: try another, such as $($port + 1)." } else { '' }
        Set-Status "Sharing couldn't start: $err$hint" 'Bad'; return
    }
    $script:SharingSince = Get-Date
    $script:SeenDevices = @{}
    Write-AppLog "Sharing on port ${port}: $(@($script:Settings.Folders | ForEach-Object { $_.Path }) -join '; ')"
    Add-Activity 'Sharing started.'
    Set-Status "Sharing. Phones can scan the code; computers can type the address." 'Good'
    Show-Sharing
}

function Stop-Sharing([string]$Why = 'Sharing stopped.') {
    if (-not $script:Server.Running) { return }
    $script:Server.Stop()
    $script:SharingSince = $null
    Write-AppLog $Why
    Add-Activity $Why
    Set-Status $Why 'Good'
    Show-Sharing
}
#endregion SHARING

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1120" Height="820" MinWidth="940" MinHeight="600" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <StackPanel Orientation="Horizontal">
        <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
        <StackPanel VerticalAlignment="Center">
          <TextBlock Text="Quick LAN Share" FontSize="20" FontWeight="SemiBold"/>
          <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
        </StackPanel>
      </StackPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <ScrollViewer VerticalScrollBarVisibility="Auto">
      <StackPanel Margin="16,14,16,14">
        <!-- Sharing -->
        <Border CornerRadius="10" Background="{Band}" Padding="20,16">
          <DockPanel>
            <Border x:Name="QrFrame" DockPanel.Dock="Right" Width="196" Height="196" CornerRadius="10" Background="White" Padding="6" Margin="18,0,0,0" VerticalAlignment="Center">
              <Grid>
                <TextBlock x:Name="QrNone" Text="The QR code shows here while sharing" Foreground="#5A6170" FontSize="12.5" TextWrapping="Wrap" TextAlignment="Center" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="14"/>
                <Image x:Name="ImgQr" RenderOptions.BitmapScalingMode="NearestNeighbor"/>
              </Grid>
            </Border>
            <StackPanel VerticalAlignment="Center">
              <StackPanel Orientation="Horizontal">
                <Ellipse x:Name="Dot" Width="14" Height="14" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <TextBlock x:Name="TxtState" FontSize="21" FontWeight="SemiBold"/>
              </StackPanel>
              <TextBlock x:Name="TxtHow" TextWrapping="Wrap" Margin="0,6,0,0"/>
              <DockPanel Margin="0,12,0,0" LastChildFill="False">
                <TextBlock Text="Address" VerticalAlignment="Center" Margin="0,0,10,0" Foreground="{Soft}"/>
                <ComboBox x:Name="CmbAddress" Width="300" Margin="0,0,8,0"/>
                <Button x:Name="BtnCopy" Content="Copy address" Style="{StaticResource Small}" Margin="0"/>
              </DockPanel>
              <TextBlock x:Name="TxtPin" FontSize="16" FontWeight="SemiBold" Margin="0,10,0,0"/>
              <WrapPanel Margin="0,14,0,0">
                <Button x:Name="BtnShare" Style="{StaticResource Accent}" MinWidth="150" FontSize="15"/>
                <TextBlock Text="Stop by itself" VerticalAlignment="Center" Margin="8,0,8,0"/>
                <ComboBox x:Name="CmbStop" Width="190" Margin="0"/>
                <TextBlock x:Name="TxtLeft" VerticalAlignment="Center" Foreground="{Soft}" Margin="12,0,0,0"/>
              </WrapPanel>
            </StackPanel>
          </DockPanel>
        </Border>
        <Grid Margin="0,14,0,0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="3*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="2*"/></Grid.ColumnDefinitions>
          <!-- Folders -->
          <Border Style="{StaticResource Card}" Padding="18,14">
            <DockPanel>
              <DockPanel DockPanel.Dock="Top">
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                  <Button x:Name="BtnAdd" Content="Add folder..." Style="{StaticResource Small}"/>
                  <Button x:Name="BtnRemove" Content="Remove folder" Style="{StaticResource Small}" Margin="0" ToolTip="Take the folder off the list (the folder itself isn't touched)"/>
                </StackPanel>
                <TextBlock Text="Shared folders" FontSize="17" FontWeight="SemiBold" VerticalAlignment="Center"/>
              </DockPanel>
              <DockPanel x:Name="NamePanel" DockPanel.Dock="Bottom" Margin="0,12,0,0">
                <Button x:Name="BtnOpen" DockPanel.Dock="Right" Content="Open folder" Style="{StaticResource Small}" Margin="8,0,0,0"/>
                <TextBlock Text="Name on the page" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <TextBox x:Name="TxtName" Style="{StaticResource ClearBox}"/>
              </DockPanel>
              <TextBlock x:Name="TxtNoFolders" DockPanel.Dock="Top" Text="No folders yet: Add folder... picks one to share." Foreground="{Soft}" Margin="0,12,0,0" TextWrapping="Wrap"/>
              <ListBox x:Name="LstFolders" Margin="0,10,0,0" MinHeight="150" MaxHeight="260" BorderBrush="{Line}" BorderThickness="1" Background="{Field}"
                       ScrollViewer.HorizontalScrollBarVisibility="Disabled">
                <ListBox.ItemTemplate>
                  <DataTemplate>
                    <StackPanel Margin="4,5">
                      <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                      <TextBlock Text="{Binding Line}" Foreground="{Binding Tone}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                  </DataTemplate>
                </ListBox.ItemTemplate>
              </ListBox>
            </DockPanel>
          </Border>
          <!-- Options -->
          <Border Grid.Column="2" Style="{StaticResource Card}" Padding="18,14">
            <StackPanel>
              <TextBlock Text="Options" FontSize="17" FontWeight="SemiBold"/>
              <CheckBox x:Name="ChkPin" Content="Ask for a PIN on the other device" Margin="0,12,0,0"/>
              <StackPanel x:Name="PinPanel" Orientation="Horizontal" Margin="28,8,0,0">
                <TextBox x:Name="TxtPinBox" Style="{StaticResource ClearBox}" Width="150" ToolTip="4 to 8 digits"/>
                <Button x:Name="BtnNewPin" Content="New PIN" Style="{StaticResource Small}" Margin="8,0,0,0"/>
              </StackPanel>
              <CheckBox x:Name="ChkAutoStart" Content="Start sharing when the app opens" Margin="0,14,0,0"/>
              <StackPanel Orientation="Horizontal" Margin="0,14,0,0">
                <TextBlock Text="Port" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <TextBox x:Name="TxtPort" Style="{StaticResource ClearBox}" Width="130" ToolTip="1024 to 65535; 8090 to start with"/>
              </StackPanel>
              <Border Height="1" Background="{Line}" Margin="0,16,0,12"/>
              <TextBlock x:Name="TxtNetwork" TextWrapping="Wrap" FontSize="12.5"/>
              <TextBlock x:Name="TxtFirewall" TextWrapping="Wrap" FontSize="12.5" Foreground="{Soft}" Margin="0,6,0,0"/>
              <Button x:Name="BtnFirewall" Content="Let devices through the firewall" Style="{StaticResource Small}" HorizontalAlignment="Left" Margin="0,8,0,0"/>
            </StackPanel>
          </Border>
        </Grid>
        <!-- Activity -->
        <Border Style="{StaticResource Card}" Padding="18,14" Margin="0,14,0,0">
          <DockPanel>
            <DockPanel DockPanel.Dock="Top">
              <Button x:Name="BtnClearActivity" DockPanel.Dock="Right" Content="Clear list" Style="{StaticResource Small}" Margin="0"/>
              <TextBlock Text="Activity" FontSize="17" FontWeight="SemiBold" VerticalAlignment="Center"/>
              <TextBlock x:Name="TxtDevices" Foreground="{Soft}" VerticalAlignment="Center" Margin="14,0,0,0"/>
            </DockPanel>
            <TextBlock x:Name="TxtNoActivity" DockPanel.Dock="Top" Text="Nothing yet." Foreground="{Soft}" Margin="0,10,0,0"/>
            <ListBox x:Name="LstActivity" Style="{StaticResource MiniList}" Margin="0,10,0,0" MinHeight="120" MaxHeight="260"/>
          </DockPanel>
        </Border>
      </StackPanel>
    </ScrollViewer>
  </DockPanel>
</Window>
'@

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

function Get-PageAddress {
    $a = if ($env:QLS_SHOW_ADDRESS) { $env:QLS_SHOW_ADDRESS } else { [string]$script:UI.CmbAddress.SelectedItem }
    if (-not $a -or $a -eq 'No network address') { return '' }
    $a = ($a -split ' ')[0]
    return "http://$($a):$($script:Server.Port)/"
}

function Show-Sharing {
    <# The sharing band, the QR code and the summary. #>
    $ui = $script:UI
    $on = $script:Server.Running
    $n = @($script:Settings.Folders).Count
    $ui.Dot.Fill = Get-Brush $(if ($on) { 'Good' } else { 'Soft' })
    $ui.TxtState.Text = if ($on) { "Sharing $n folder$(if ($n -ne 1) { 's' })" } else { 'Not sharing' }
    $ui.BtnShare.Content = if ($on) { 'Stop sharing' } else { 'Start sharing' }
    $addr = if ($on) { Get-PageAddress } else { '' }
    if ($on -and $addr) {
        $ui.TxtHow.Text = "On a phone or tablet on the same network, scan the code with the camera. On a computer, type $addr into the web browser."
        $ui.ImgQr.Source = New-QrImage $addr
        $ui.QrNone.Visibility = 'Collapsed'
    } else {
        $ui.TxtHow.Text = if ($on) { 'This PC has no home network address: is it connected?' } else { 'Pick the folders below, then Start sharing. Phones, tablets and computers on the same network get a page to download from.' }
        $ui.ImgQr.Source = $null
        $ui.QrNone.Visibility = 'Visible'
    }
    $pin = $script:Server.Pin
    $ui.TxtPin.Text = if ($on -and $pin) { "PIN to type on the other device: $pin" } else { '' }
    $ui.TxtPin.Visibility = if ($ui.TxtPin.Text) { 'Visible' } else { 'Collapsed' }
    $ui.TxtSummary.Text = if ($on) { "Sharing at $addr" } else { "$n folder$(if ($n -ne 1) { 's' }) ready to share" }
    Update-TimeLeft
}

function Update-TimeLeft {
    $ui = $script:UI
    $mins = [int]$script:Settings.StopAfter
    if ($script:Server.Running -and $mins -gt 0 -and $script:SharingSince) {
        $left = $script:SharingSince.AddMinutes($mins) - (Get-Date)
        if ($left.TotalSeconds -le 0) { Stop-Sharing "Sharing stopped by itself after $(Format-Minutes $mins)."; return }
        $ui.TxtLeft.Text = if ($left.TotalMinutes -ge 60) { 'Stops in {0} h {1:00} min' -f [int][Math]::Floor($left.TotalHours), $left.Minutes } else { "Stops in $([int][Math]::Ceiling($left.TotalMinutes)) min" }
    } else { $ui.TxtLeft.Text = '' }
}

function Format-Minutes([int]$Mins) { if ($Mins -lt 60) { return "$Mins minute$(if ($Mins -ne 1) { 's' })" }; $h = $Mins / 60; return "$h hour$(if ($h -ne 1) { 's' })" }

function Show-Folders {
    $ui = $script:UI
    $keep = $ui.LstFolders.SelectedIndex
    $rows = @(foreach ($f in $script:Settings.Folders) {
            $there = Test-Path -LiteralPath $f.Path -PathType Container
            $shown = $f.Path
            if ($env:QLS_SHOW_ROOT -and $env:QLS_SHOW_ROOT.Contains('|')) { $sr = $env:QLS_SHOW_ROOT -split '\|'; $shown = $shown.Replace($sr[0], $sr[1]) }   # screenshots: a made-up place
            [pscustomobject]@{ Name = $f.Name; Line = $(if ($there) { $shown } else { "$shown  (not there at the moment)" }); Tone = (Get-Brush $(if ($there) { 'Soft' } else { 'Warn' })); Path = $f.Path }
        })
    $script:Filling = $true
    $ui.LstFolders.ItemsSource = $rows
    if ($rows.Count) { $ui.LstFolders.SelectedIndex = [Math]::Max(0, [Math]::Min($keep, $rows.Count - 1)) }
    $script:Filling = $false
    $ui.TxtNoFolders.Visibility = if ($rows.Count) { 'Collapsed' } else { 'Visible' }
    $ui.LstFolders.Visibility = if ($rows.Count) { 'Visible' } else { 'Collapsed' }
    Show-SelectedFolder
}

function Show-SelectedFolder {
    $ui = $script:UI
    $i = $ui.LstFolders.SelectedIndex
    $has = $i -ge 0 -and $i -lt @($script:Settings.Folders).Count
    $ui.NamePanel.IsEnabled = $has; $ui.BtnRemove.IsEnabled = $has
    $script:Filling = $true
    $ui.TxtName.Text = if ($has) { @($script:Settings.Folders)[$i].Name } else { '' }
    $script:Filling = $false
}

function Get-UniqueName([string]$Name, [int]$Skip = -1) {
    <# A name for the page that no other shared folder has ("Photos (2)" for a second Photos). #>
    $base = ($Name -replace '[\\/:*?"<>|]', ' ' -replace '\s+', ' ').Trim().TrimEnd('.')
    if (-not $base) { $base = 'Folder' }
    $taken = @(for ($k = 0; $k -lt @($script:Settings.Folders).Count; $k++) { if ($k -ne $Skip) { @($script:Settings.Folders)[$k].Name.ToLowerInvariant() } })
    $try = $base; $n = 2
    while ($taken -contains $try.ToLowerInvariant()) { $try = "$base ($n)"; $n++ }
    return $try
}

function Add-SharedFolder {
    $start = if (@($script:Settings.Folders).Count) { @($script:Settings.Folders)[-1].Path } else { [Environment]::GetFolderPath('MyPictures') }
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Choose a folder to share'
    if ($start -and (Test-Path -LiteralPath $start)) { $dlg.SelectedPath = $start }
    if ($dlg.ShowDialog($script:Window) -ne 'OK') { return }
    $path = $dlg.SelectedPath
    if (-not $path) { return }
    if (@($script:Settings.Folders | Where-Object { $_.Path.TrimEnd('\') -eq $path.TrimEnd('\') }).Count) { Set-Status 'That folder is already shared.' 'Warn'; return }
    $leaf = Split-Path -Leaf $path.TrimEnd('\')
    if (-not $leaf) { $leaf = "Drive $($path.Substring(0, 1))" }
    $script:Settings.Folders = @($script:Settings.Folders) + @([ordered]@{ Name = (Get-UniqueName $leaf); Path = $path })
    Save-AppSetting; Update-ServerFolders; Show-Folders
    $script:UI.LstFolders.SelectedIndex = @($script:Settings.Folders).Count - 1
    Set-Status "Added $path$(if ($script:Server.Running) { ': the other devices can see it now' })." 'Good'
    Show-Sharing
}

function Remove-SharedFolder {
    $i = $script:UI.LstFolders.SelectedIndex
    if ($i -lt 0) { return }
    $f = @($script:Settings.Folders)[$i]
    $script:Settings.Folders = @(for ($k = 0; $k -lt @($script:Settings.Folders).Count; $k++) { if ($k -ne $i) { @($script:Settings.Folders)[$k] } })
    Save-AppSetting; Update-ServerFolders; Show-Folders
    Set-Status "$($f.Name) is no longer shared. The folder itself hasn't been touched." 'Good'
    if ($script:Server.Running -and -not @($script:Settings.Folders).Count) { Stop-Sharing 'Sharing stopped: no folders are left to share.' } else { Show-Sharing }
}

function Add-Activity([string]$Text, [switch]$Keep) {
    $line = "$((Get-Date).ToString('HH:mm:ss'))    $Text"
    $script:Activity.Insert(0, $line)
    while ($script:Activity.Count -gt 300) { $script:Activity.RemoveAt($script:Activity.Count - 1) }
    if ($Keep) { try { Add-Content -LiteralPath $script:ActivityPath -Value "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $Text" -Encoding UTF8 } catch { Write-Verbose 'no activity log' } }
    $ui = $script:UI
    if ($ui) { $ui.TxtNoActivity.Visibility = 'Collapsed'; $ui.LstActivity.Visibility = 'Visible' }
}

function Read-ServerEvents {
    <# What the server did since the last look: shown in Activity (downloads kept in activity.log too). #>
    $e = $null
    $changed = $false
    while ($script:Server.Events.TryDequeue([ref]$e)) {
        $p = $e -split '\|'
        $ip = $p[1]
        $new = -not $script:SeenDevices.ContainsKey($ip)
        $script:SeenDevices[$ip] = Get-Date
        switch ($p[0]) {
            'page' { if ($new) { Add-Activity "$ip opened the page." } }
            'pin-ok' { Add-Activity "$ip typed the PIN." }
            'pin-wrong' { Add-Activity "$ip typed a wrong PIN." -Keep }
            'file' {
                $sent = [long]$p[3]; $total = [long]$p[4]
                $what = $p[2]
                if ($p[5] -eq 'part') { Add-Activity "$ip is playing or opening $what ($([QuickLanShare.ShareServer]::Size($total)))." -Keep }
                elseif ($sent -ge $total) { Add-Activity "$ip downloaded $what ($([QuickLanShare.ShareServer]::Size($total)))." -Keep }
                else { Add-Activity "$ip stopped part way through $what ($([QuickLanShare.ShareServer]::Size($sent)) of $([QuickLanShare.ShareServer]::Size($total)))." }
            }
        }
        $changed = $true
    }
    if ($changed -or $script:SeenDevices.Count) {
        $n = $script:SeenDevices.Count
        $script:UI.TxtDevices.Text = if ($n) { "$n device$(if ($n -ne 1) { 's' }) since sharing started" } else { '' }
    }
}

function Show-Options {
    $ui = $script:UI; $s = $script:Settings
    $script:Filling = $true
    $ui.ChkPin.IsChecked = ($s.UsePin -eq 'True')
    if ($ui.TxtPinBox.Text -ne $s.Pin) { $ui.TxtPinBox.Text = $s.Pin }
    $ui.PinPanel.IsEnabled = ($s.UsePin -eq 'True'); $ui.PinPanel.Opacity = if ($s.UsePin -eq 'True') { 1 } else { 0.5 }
    $ui.ChkAutoStart.IsChecked = ($s.AutoStart -eq 'True')
    if ($ui.TxtPort.Text -ne $s.Port) { $ui.TxtPort.Text = $s.Port }
    $script:Filling = $false
}

function Show-Network {
    $ui = $script:UI
    $keep = [string]$ui.CmbAddress.SelectedItem
    $ui.CmbAddress.Items.Clear()
    $list = @(Get-LanAddress)
    if ($env:QLS_SHOW_ADDRESS) { $list = @([pscustomobject]@{ Address = $env:QLS_SHOW_ADDRESS; Name = 'Wi-Fi' }) }   # screenshots: a made-up address
    foreach ($a in $list) { [void]$ui.CmbAddress.Items.Add("$($a.Address)  ($($a.Name))") }
    if (-not $list.Count) { [void]$ui.CmbAddress.Items.Add('No network address') }
    $ui.CmbAddress.SelectedIndex = [Math]::Max(0, $ui.CmbAddress.Items.IndexOf($keep))
    $net = if ($env:QLS_SHOW_ADDRESS) { @{ Text = 'Network: Home Wi-Fi (Private).'; Tone = 'Soft' } } else { Get-NetworkLine }
    $ui.TxtNetwork.Text = $net.Text; $ui.TxtNetwork.Foreground = Get-Brush $net.Tone
    $port = Get-Port
    if (-not $port) { $ui.TxtFirewall.Text = ''; $ui.BtnFirewall.Visibility = 'Collapsed' }
    elseif (Test-FirewallRule $port) { $ui.TxtFirewall.Text = "Firewall: a Windows rule lets other devices in on port $port."; $ui.BtnFirewall.Visibility = 'Collapsed' }
    else { $ui.TxtFirewall.Text = "Firewall: no Windows rule for port $port yet. Only needed if other devices can't open the page (another firewall, such as ESET's, needs its own rule: see Help)."; $ui.BtnFirewall.Visibility = 'Visible' }
}

function Save-Options {
    if ($script:Filling) { return }
    $ui = $script:UI; $s = $script:Settings
    $s.UsePin = "$([bool]$ui.ChkPin.IsChecked)"
    $s.AutoStart = "$([bool]$ui.ChkAutoStart.IsChecked)"
    $pin = $ui.TxtPinBox.Text.Trim()
    $bad = ''
    if ($pin -match '^\d{4,8}$' -or -not $pin) { $s.Pin = $pin } else { $bad = 'The PIN must be 4 to 8 digits.' }
    if ($s.UsePin -eq 'True' -and -not $s.Pin) { if (-not $bad) { $bad = 'Type a PIN of 4 to 8 digits, or press New PIN.' } }
    $p = $ui.TxtPort.Text.Trim(); $pn = 0
    if ([int]::TryParse($p, [ref]$pn) -and $pn -ge 1024 -and $pn -le 65535) { $portChanged = ($s.Port -ne "$pn"); $s.Port = "$pn" } else { $portChanged = $false; if (-not $bad) { $bad = 'The port must be a number from 1024 to 65535.' } }
    Save-AppSetting
    $ui.PinPanel.IsEnabled = ($s.UsePin -eq 'True'); $ui.PinPanel.Opacity = if ($s.UsePin -eq 'True') { 1 } else { 0.5 }
    if ($script:Server.Running -and -not $bad) { Update-ServerFolders; Show-Sharing }
    if ($bad) { Set-Status $bad 'Bad' }
    elseif ($portChanged -and $script:Server.Running) { Set-Status 'Saved. The new port is used the next time you start sharing.' 'Good' }
    else { Set-Status 'Saved.' 'Good' }
    if ($portChanged) { Show-Network }
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
$script:StartLook = $script:Settings.Look
$script:Activity = New-Object System.Collections.ObjectModel.ObservableCollection[string]
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1120, $area.Width * 0.6))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(820, $area.Height * 0.85))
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
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'QrFrame', 'QrNone', 'ImgQr', 'Dot', 'TxtState', 'TxtHow', 'CmbAddress', 'BtnCopy', 'TxtPin',
        'BtnShare', 'CmbStop', 'TxtLeft', 'BtnAdd', 'BtnRemove', 'NamePanel', 'BtnOpen', 'TxtName', 'TxtNoFolders', 'LstFolders', 'ChkPin', 'PinPanel', 'TxtPinBox', 'BtnNewPin',
        'ChkAutoStart', 'TxtPort', 'TxtNetwork', 'TxtFirewall', 'BtnFirewall', 'BtnClearActivity', 'TxtDevices', 'TxtNoActivity', 'LstActivity') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Quick-LAN-Share.png'
    $ui.LstActivity.ItemsSource = $script:Activity
    $ui.LstActivity.Visibility = 'Collapsed'
    $script:StopChoices = [ordered]@{ 'Only when I stop it' = 0; 'After 15 minutes' = 15; 'After 30 minutes' = 30; 'After 1 hour' = 60; 'After 2 hours' = 120; 'After 4 hours' = 240 }
    foreach ($k in $script:StopChoices.Keys) { [void]$ui.CmbStop.Items.Add($k) }
    $pick = @($script:StopChoices.Keys | Where-Object { $script:StopChoices[$_] -eq [int]$script:Settings.StopAfter })[0]
    $ui.CmbStop.SelectedItem = if ($pick) { $pick } else { 'Only when I stop it' }
    Update-ServerFolders
    Show-Options; Show-Folders; Show-Network; Show-Sharing

    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnShare.Add_Click({ Invoke-Safely { if ($script:Server.Running) { Stop-Sharing } else { Start-Sharing } } })
    $ui.BtnCopy.Add_Click({
            $a = if ($script:Server.Running) { Get-PageAddress } else { '' }
            if (-not $a) { $x = ([string]$ui.CmbAddress.SelectedItem -split ' ')[0]; if ($x -and (Get-Port)) { $a = "http://$($x):$(Get-Port)/" } }
            if ($a) { [Windows.Clipboard]::SetText($a); Set-Status "Copied $a" 'Good' }
        })
    $ui.CmbAddress.Add_SelectionChanged({ if ($script:Server.Running) { Show-Sharing } })
    $ui.CmbStop.Add_SelectionChanged({
            $script:Settings.StopAfter = "$($script:StopChoices[[string]$ui.CmbStop.SelectedItem])"; Save-AppSetting
            if ($script:Server.Running) { $script:SharingSince = Get-Date }   # the time counts from now
            Update-TimeLeft
        })
    $ui.BtnAdd.Add_Click({ Invoke-Safely { Add-SharedFolder } })
    $ui.BtnRemove.Add_Click({ Invoke-Safely { Remove-SharedFolder } })
    $ui.BtnOpen.Add_Click({ $i = $ui.LstFolders.SelectedIndex; if ($i -ge 0) { $pth = @($script:Settings.Folders)[$i].Path; if (Test-Path -LiteralPath $pth) { Start-Process explorer.exe -ArgumentList "`"$pth`"" } else { Set-Status "$pth isn't there at the moment." 'Warn' } } })
    $ui.LstFolders.Add_SelectionChanged({ if (-not $script:Filling) { Show-SelectedFolder } })
    $ui.TxtName.Add_LostFocus({
            Invoke-Safely {
                $i = $ui.LstFolders.SelectedIndex
                if ($i -lt 0 -or $script:Filling) { return }
                $f = @($script:Settings.Folders)[$i]
                $want = $ui.TxtName.Text.Trim()
                if (-not $want) { $want = Split-Path -Leaf $f.Path.TrimEnd('\') }
                $new = Get-UniqueName $want $i
                if ($new -ne $f.Name) { $f.Name = $new; Save-AppSetting; Update-ServerFolders; Show-Folders; Set-Status "The page shows it as $new." 'Good' }
                elseif ($ui.TxtName.Text -ne $new) { Show-SelectedFolder }
            }
        })
    $ui.TxtName.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $ui.LstFolders.Focus() | Out-Null } })
    foreach ($b in $ui.ChkPin, $ui.ChkAutoStart) { $b.Add_Click({ Invoke-Safely { Save-Options } }) }
    foreach ($b in $ui.TxtPinBox, $ui.TxtPort) { $b.Add_TextChanged({ Invoke-Safely { Save-Options } }) }
    $ui.BtnNewPin.Add_Click({ $ui.TxtPinBox.Text = '{0:0000}' -f (Get-Random -Minimum 0 -Maximum 10000) })
    $ui.BtnFirewall.Add_Click({
            Invoke-Safely {
                $port = Get-Port; if (-not $port) { return }
                Set-Status 'Windows will ask for permission to add the rule...' 'Soft'
                $p = Add-FirewallRule $port
                if ($p) { Set-Status $p 'Bad' } else { Set-Status "Done: Windows lets devices on your home network reach port $port." 'Good' }
                Show-Network
            }
        })
    $ui.BtnClearActivity.Add_Click({ $script:Activity.Clear(); $ui.LstActivity.Visibility = 'Collapsed'; $ui.TxtNoActivity.Visibility = 'Visible' })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } })

    # Every second: what the server did, and the time left. Every 30 seconds: the network.
    $script:Ticks = 0
    $script:Tick = New-Object Windows.Threading.DispatcherTimer
    $script:Tick.Interval = [TimeSpan]::FromSeconds(1)
    $script:Tick.Add_Tick({
            try {
                Read-ServerEvents; Update-TimeLeft
                $script:Ticks++
                if ($script:Ticks % 30 -eq 0) { Show-Network; Show-Folders; if ($script:Server.Running) { Show-Sharing } }
            } catch { Write-AppLog "Refresh: $($_.Exception.Message)" }
        })

    $window.Add_ContentRendered({
            Invoke-Safely {
                $script:Tick.Start()
                if ($script:Settings.AutoStart -eq 'True' -and @($script:Settings.Folders).Count) { Start-Sharing }
                if ($env:QLS_TEST_HOOK) { . $env:QLS_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $script:Tick.Stop()
            if ($script:Server.Running) { $script:Server.Stop(); Write-AppLog 'Sharing stopped: the app closed.' }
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
