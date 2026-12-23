# What windows.mjs needs of Windows itself: windows put in their place, photographs of the screen, a key held down, a
# sentence said aloud.
param([string]$Deed, [string]$What, [string]$Program = 'openramble-desktop')

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Ramble -Name Win -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Edges { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Edges edges);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string kind, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr size, System.Text.StringBuilder text);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr window, uint message, UIntPtr word, string text, uint flags, uint wait, out UIntPtr result);
'@

function Its-Window {
    $window = (Get-Process $Program | Where-Object MainWindowHandle -ne 0 | Select-Object -First 1).MainWindowHandle
    if (-not $window) { throw "$Program shows no window" }
    $window
}

function Its-Edges {
    $edges = New-Object Ramble.Win+Edges
    [void][Ramble.Win]::GetWindowRect((Its-Window), [ref]$edges)
    $edges
}

function Photograph($place) {
    $picture = New-Object System.Drawing.Bitmap $place.Width, $place.Height
    [System.Drawing.Graphics]::FromImage($picture).CopyFromScreen($place.Location, [System.Drawing.Point]::Empty, $place.Size)
    $picture
}

function Hold([bool]$down) {
    # Right Ctrl: an extended key, as a keyboard sends it.
    [Ramble.Win]::keybd_event(0xA3, 0x1D, $(if ($down) { 1 } else { 3 }), [UIntPtr]::Zero)
}

function Say([string]$sound) { (New-Object System.Media.SoundPlayer $sound).PlaySync() }

switch ($Deed) {
    # Everything that lies on the desk goes down to the taskbar.
    tidy { (New-Object -ComObject Shell.Application).MinimizeAll() }
    place {
        $x, $y, $width, $height = $What -split ','
        [void][Ramble.Win]::MoveWindow((Its-Window), $x, $y, $width, $height, $true)
    }
    # A click on the title bar: a program that nobody clicked may not come forward by itself.
    front {
        $edges = Its-Edges
        [void][Ramble.Win]::SetCursorPos([int](($edges.Left + $edges.Right) / 2), $edges.Top + 16)
        [Ramble.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
        [Ramble.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 300
        [void][Ramble.Win]::SetCursorPos(1900, 500)
    }
    photo { (Photograph ([System.Windows.Forms.Screen]::PrimaryScreen.Bounds)).Save($What, [System.Drawing.Imaging.ImageFormat]::Png) }
    # The colour behind the list, where no word stands.
    ground {
        $edges = Its-Edges
        $place = New-Object System.Drawing.Rectangle ($edges.Left + 11), ([int](($edges.Top + $edges.Bottom) / 2)), 1, 1
        $colour = (Photograph $place).GetPixel(0, 0)
        "$($colour.R) $($colour.G) $($colour.B)"
    }
    say { Say $What }
    # Into whatever window is in front, as a person does it.
    dictate {
        Hold $true
        Start-Sleep -Milliseconds 700
        Say $What
        Start-Sleep -Milliseconds 400
        Hold $false
    }
    # The words that stand in Notepad.
    typed {
        $page = [Ramble.Win]::FindWindowEx((Its-Window), [IntPtr]::Zero, 'Edit', [NullString]::Value)
        $text = New-Object System.Text.StringBuilder 4096
        [void][Ramble.Win]::SendMessage($page, 0x000D, [IntPtr]4096, $text)
        $text.ToString()
    }
    dark {
        $colours = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
        foreach ($name in 'AppsUseLightTheme', 'SystemUsesLightTheme') { Set-ItemProperty $colours $name ([int]($What -ne 'on')) }
        $result = [UIntPtr]::Zero
        [void][Ramble.Win]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [UIntPtr]::Zero, 'ImmersiveColorSet', 2, 5000, [ref]$result)
    }
}
