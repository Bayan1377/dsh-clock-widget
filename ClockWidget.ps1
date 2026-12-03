<#
.SYNOPSIS
    Виджет-часы на рабочем столе Windows.

.DESCRIPTION
    Небольшая полупрозрачная карточка с временем и датой.
    - перетаскивание мышью — положение (запоминается в settings.json);
    - правый клик — меню: город, поверх окон, секунды, 12/24 часа, размер, автозапуск, выход;
    - второй экземпляр молча выходит (именованный мьютекс);
    - без окна консоли запускается через start-clock.vbs.

.PARAMETER Preview
    Путь к PNG: нарисовать карточку в файл и выйти (проверка вида без снимка экрана).
    Настройки и clock.pid не трогаются.

.PARAMETER ResetSettings
    Забыть сохранённые настройки. Если виджет запущен — он останавливается и поднимается заново.
#>
param(
    [string]$Preview,
    [switch]$ResetSettings
)

$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# trap до dot-source: падение в общих функциях тоже должно попасть в журнал.
trap {
    $text = '{0}  {1}' -f (Get-Date -Format 's'), $_.Exception.Message
    if ($_.ScriptStackTrace) { $text += "`r`n" + $_.ScriptStackTrace }
    try { Add-Content -LiteralPath (Join-Path $Root 'clock-error.log') -Value $text -ErrorAction SilentlyContinue } catch { }
    break
}

$script:ClockRoot = $Root
. (Join-Path $Root 'ClockCommon.ps1')

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# Чёткий текст при масштабе экрана 125/150 %: только до создания окна.
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClockDpi {
    [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int awareness);
}
'@ -ErrorAction Stop
    [void][ClockDpi]::SetProcessDpiAwareness(1)
} catch { }

$script:Ru = [System.Globalization.CultureInfo]::GetCultureInfo('ru-RU')

# Сброс: останавливаем текущий экземпляр (иначе он держит мьютекс и новый запуск
# молча выйдет, не тронув файл), удаляем настройки и поднимаем виджет заново.
# Сброс сразу возвращает управление — окно открывает отдельный скрытый процесс.
if ($ResetSettings -and -not $Preview) {
    if (Get-ClockWidgetProcess) { [void](Stop-ClockWidget) }
    if (Test-Path -LiteralPath $script:ClockSettings) {
        Remove-Item -LiteralPath $script:ClockSettings -Force -ErrorAction SilentlyContinue
    }
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') `
        -ArgumentList ('//B //Nologo "' + $script:ClockLauncher + '"') -WorkingDirectory $script:ClockRoot
    return
}

if (-not $Preview) {
    $script:Mutex = New-Object System.Threading.Mutex($false, 'Local\DshDesktopClockWidget')
    if (-not $script:Mutex.WaitOne(0)) { exit 0 }
}

# ---------------------------------------------------------------- города
# Смещения фиксированные: в России перевода часов нет с 2014 года,
# поэтому часовой пояс города — константа и не ломается при обновлении tzdata.
# Ключ 'local' — системное время ПК (у него отдельно учитывается летнее время).
$script:Regions = @(
    @{ Key = 'local';       Label = 'Местное время';            Offset = $null },
    @{ Key = 'kaliningrad'; Label = 'Калининград';              Offset = 2 },
    @{ Key = 'moscow';      Label = 'Москва';                    Offset = 3 },
    @{ Key = 'samara';      Label = 'Самара';                    Offset = 4 },
    @{ Key = 'tolyatti';    Label = 'Тольятти';                  Offset = 4 },
    @{ Key = 'ekb';         Label = 'Екатеринбург';              Offset = 5 },
    @{ Key = 'omsk';        Label = 'Омск';                      Offset = 6 },
    @{ Key = 'nsk';         Label = 'Новосибирск';               Offset = 7 },
    @{ Key = 'krasnoyarsk'; Label = 'Красноярск';                Offset = 7 },
    @{ Key = 'irkutsk';     Label = 'Иркутск';                   Offset = 8 },
    @{ Key = 'yakutsk';     Label = 'Якутск';                    Offset = 9 },
    @{ Key = 'vladivostok'; Label = 'Владивосток';               Offset = 10 },
    @{ Key = 'magadan';     Label = 'Магадан';                   Offset = 11 },
    @{ Key = 'kamchatka';   Label = 'Петропавловск-Камчатский';  Offset = 12 }
)

function Find-Region([string]$key) {
    foreach ($region in $script:Regions) {
        if ($region.Key -eq $key) { return $region }
    }
    return $null
}

# ---------------------------------------------------------------- настройки
$script:DefaultSettings = [ordered]@{
    x       = $null
    y       = $null
    region  = 'local'
    topmost = $true
    seconds = $true
    hour12  = $false
    scale   = 1.0
}

function Test-IsNumber($value) {
    return ($value -is [int]) -or ($value -is [long]) -or ($value -is [double]) -or
           ($value -is [single]) -or ($value -is [decimal])
}

# Файл настроек можно править руками, поэтому значения проверяются:
# опечатка в scale не должна раздувать окно, а мусор в x/y — ронять запуск.
function Normalize-Settings($s) {
    if (-not (Test-IsNumber $s.scale)) {
        Write-ClockLog ('settings: scale "' + $s.scale + '" не число — взято 1.0')
        $s.scale = 1.0
    }
    $s.scale = [double]$s.scale
    if ($s.scale -lt 0.6 -or $s.scale -gt 2.0 -or [double]::IsNaN($s.scale)) {
        Write-ClockLog ('settings: scale ' + $s.scale + ' вне 0.6-2.0 — взято 1.0')
        $s.scale = 1.0
    }

    foreach ($key in @('x', 'y')) {
        if ($null -eq $s[$key]) { continue }
        if (-not (Test-IsNumber $s[$key])) {
            Write-ClockLog ('settings: ' + $key + ' не число — сброшено')
            $s[$key] = $null
            continue
        }
        $v = [double]$s[$key]
        if ($v -lt -100000 -or $v -gt 100000 -or [double]::IsNaN($v)) {
            Write-ClockLog ('settings: ' + $key + ' = ' + $v + ' вне границ — сброшено')
            $s[$key] = $null
        }
    }

    $region = Find-Region ([string]$s.region)
    if ($null -eq $region) {
        Write-ClockLog ('settings: города "' + $s.region + '" нет в списке — взято местное время')
        $s.region = 'local'
    } else {
        $s.region = $region.Key
    }

    $s.topmost = [bool]$s.topmost
    $s.seconds = [bool]$s.seconds
    $s.hour12 = [bool]$s.hour12
    return $s
}

function Read-Settings {
    $s = [ordered]@{}
    foreach ($key in $script:DefaultSettings.Keys) { $s[$key] = $script:DefaultSettings[$key] }

    if (Test-Path -LiteralPath $script:ClockSettings) {
        try {
            $raw = Get-Content -LiteralPath $script:ClockSettings -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($key in @($s.Keys)) {
                $prop = $raw.PSObject.Properties[$key]
                if ($null -ne $prop -and $null -ne $prop.Value) { $s[$key] = $prop.Value }
            }
        } catch {
            Write-ClockLog ('settings.json не прочитан: ' + $_.Exception.Message)
        }
    }
    return Normalize-Settings $s
}

function Save-Settings {
    if ($Preview) { return }
    try {
        $json = $script:settings | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($script:ClockSettings, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-ClockLog ('settings.json не сохранён: ' + $_.Exception.Message)
    }
}

$script:settings = Read-Settings
$script:regionEntry = Find-Region ([string]$script:settings.region)
if ($null -eq $script:regionEntry) { $script:regionEntry = $script:Regions[0] }

# ---------------------------------------------------------------- палитра
function New-Brush([string]$hex) {
    $color = [System.Windows.Media.ColorConverter]::ConvertFromString($hex)
    return [System.Windows.Media.SolidColorBrush]::new($color)
}

# ---------------------------------------------------------------- окно
$script:win = [System.Windows.Window]::new()
$script:win.WindowStyle = [System.Windows.WindowStyle]::None
$script:win.AllowsTransparency = $true
$script:win.Background = [System.Windows.Media.Brushes]::Transparent
# Без «поверх окон» виджет не найти, если он не в панели задач и не в Alt+Tab.
$script:win.ShowInTaskbar = -not [bool]$script:settings.topmost
$script:win.ShowActivated = $false
$script:win.ResizeMode = [System.Windows.ResizeMode]::NoResize
$script:win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
$script:win.Topmost = [bool]$script:settings.topmost
$script:win.Title = 'DSH Clock Widget'
$script:win.UseLayoutRounding = $true
$script:win.SnapsToDevicePixels = $true
$script:win.ToolTip = 'Перетащите мышью — положение. Правый клик — настройки.'

$shell = [System.Windows.Controls.Grid]::new()
$shell.Margin = [System.Windows.Thickness]::new(14)

$script:card = [System.Windows.Controls.Border]::new()
$script:card.CornerRadius = [System.Windows.CornerRadius]::new(22)
$script:card.Background = New-Brush '#D90E1116'
$script:card.BorderBrush = New-Brush '#1FFFFFFF'
$script:card.BorderThickness = [System.Windows.Thickness]::new(1)

$shadow = [System.Windows.Media.Effects.DropShadowEffect]::new()
$shadow.BlurRadius = 18
$shadow.ShadowDepth = 2
$shadow.Direction = 270
$shadow.Opacity = 0.35
$shadow.Color = [System.Windows.Media.Colors]::Black
$script:card.Effect = $shadow

$script:stack = [System.Windows.Controls.StackPanel]::new()
$script:stack.Orientation = [System.Windows.Controls.Orientation]::Vertical
$script:stack.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$script:stack.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center

$displayFont = [System.Windows.Media.FontFamily]::new('Segoe UI Variable Display, Segoe UI')
$textFont = [System.Windows.Media.FontFamily]::new('Segoe UI Variable Text, Segoe UI')

# Город над временем: видно, чьё время на карточке.
$script:tRegion = [System.Windows.Controls.TextBlock]::new()
$script:tRegion.FontFamily = $textFont
$script:tRegion.FontWeight = [System.Windows.FontWeights]::SemiBold
$script:tRegion.Foreground = New-Brush '#5CFFFFFF'
$script:tRegion.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
$script:tRegion.Text = 'МЕСТНОЕ ВРЕМЯ'

# Время и секунды — один TextBlock с двумя Run: WPF сам выравнивает их по базовой линии.
$script:tTime = [System.Windows.Controls.TextBlock]::new()
$script:tTime.FontFamily = $displayFont
$script:tTime.FontWeight = [System.Windows.FontWeights]::Light
$script:tTime.Foreground = New-Brush '#FBFFFFFF'
$script:tTime.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center

$script:runMain = [System.Windows.Documents.Run]::new('--:--')
$script:runSec = [System.Windows.Documents.Run]::new('')
$script:runSec.FontFamily = $textFont
$script:runSec.FontWeight = [System.Windows.FontWeights]::Normal
$script:runSec.Foreground = New-Brush '#8FFFFFFF'

$script:tTime.Inlines.Add($script:runMain) | Out-Null
$script:tTime.Inlines.Add($script:runSec) | Out-Null

$script:tDate = [System.Windows.Controls.TextBlock]::new()
$script:tDate.FontFamily = $textFont
$script:tDate.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
$script:tDate.Foreground = New-Brush '#A8FFFFFF'
$script:tDate.Text = 'сегодня'

$script:stack.Children.Add($script:tRegion) | Out-Null
$script:stack.Children.Add($script:tTime) | Out-Null
$script:stack.Children.Add($script:tDate) | Out-Null
$script:card.Child = $script:stack
$shell.Children.Add($script:card) | Out-Null
$script:win.Content = $shell

# ---------------------------------------------------------------- размер и время
function Apply-Size {
    $k = [double]$script:settings.scale
    $script:win.Width = [math]::Round(222 * $k + 28)
    $script:win.Height = [math]::Round(136 * $k + 28)
    $script:stack.Margin = [System.Windows.Thickness]::new(
        [math]::Round(20 * $k), [math]::Round(13 * $k),
        [math]::Round(20 * $k), [math]::Round(12 * $k))
    $script:tRegion.FontSize = [math]::Round(10.5 * $k, 1)
    $script:tRegion.Margin = [System.Windows.Thickness]::new(0, 0, 0, [math]::Round(4 * $k))
    $script:tTime.FontSize = [math]::Round(50 * $k, 1)
    $script:runSec.FontSize = [math]::Round(15 * $k, 1)
    $script:tDate.FontSize = [math]::Round(13 * $k, 1)
    $script:tDate.Margin = [System.Windows.Thickness]::new(0, [math]::Round(6 * $k), 0, 0)
}

function Update-Clock {
    $entry = $script:regionEntry
    if ($null -eq $entry.Offset) {
        $now = Get-Date
    } else {
        $now = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours([double]$entry.Offset)).DateTime
    }

    $marker = ''
    if ($script:settings.hour12) {
        $script:runMain.Text = $now.ToString('h:mm', $script:Ru)
        $marker = if ($now.Hour -lt 12) { 'AM' } else { 'PM' }
    } else {
        $script:runMain.Text = $now.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    $tail = ''
    if ($script:settings.seconds) {
        $tail = $now.ToString('ss') + $(if ($marker) { ' ' + $marker } else { '' })
    } elseif ($marker) {
        $tail = $marker
    }
    $script:runSec.Text = if ($tail) { ' ' + $tail } else { '' }

    $script:tRegion.Text = ([string]$entry.Label).ToUpper($script:Ru)

    $date = $now.ToString('dddd, d MMMM', $script:Ru)
    $script:tDate.Text = $date.Substring(0, 1).ToUpper($script:Ru) + $date.Substring(1)

    # Без секунд незачем просыпаться четыре раза в секунду.
    $interval = if ($script:settings.seconds) { 250 } else { 1000 }
    if ($script:timer.Interval.TotalMilliseconds -ne $interval) {
        $script:timer.Interval = [TimeSpan]::FromMilliseconds($interval)
    }
}

# Угол — правый нижний, над панелью задач: там нет кнопок окон,
# которые виджет перекрывал бы, если стоит поверх остальных.
function Set-DefaultPosition {
    $area = [System.Windows.SystemParameters]::WorkArea
    $script:win.Left = [math]::Round($area.Right - $script:win.Width - 24)
    $script:win.Top = [math]::Round($area.Bottom - $script:win.Height - 24)
}

function Restore-Position {
    $x = $script:settings.x
    $y = $script:settings.y
    if ($null -ne $x -and $null -ne $y) {
        $x = [double]$x
        $y = [double]$y
        $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
        $vt = [System.Windows.SystemParameters]::VirtualScreenTop
        $vr = $vl + [System.Windows.SystemParameters]::VirtualScreenWidth
        $vb = $vt + [System.Windows.SystemParameters]::VirtualScreenHeight
        $w = $script:win.Width
        $h = $script:win.Height
        $visible = ($x + $w * 0.6 -gt $vl) -and ($x + $w * 0.4 -lt $vr) -and
                   ($y + $h * 0.6 -gt $vt) -and ($y + $h * 0.4 -lt $vb)
        if ($visible) {
            $script:win.Left = $x
            $script:win.Top = $y
            return
        }
    }
    Set-DefaultPosition
}

# После смены размера окно не должно уехать за край виртуального экрана
# (в границах всех мониторов, а не только основного).
function Clamp-ToScreen {
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vr = $vl + [System.Windows.SystemParameters]::VirtualScreenWidth
    $vb = $vt + [System.Windows.SystemParameters]::VirtualScreenHeight
    if ($script:win.Left + $script:win.Width -gt $vr) { $script:win.Left = $vr - $script:win.Width - 8 }
    if ($script:win.Left -lt $vl) { $script:win.Left = $vl + 8 }
    if ($script:win.Top + $script:win.Height -gt $vb) { $script:win.Top = $vb - $script:win.Height - 8 }
    if ($script:win.Top -lt $vt) { $script:win.Top = $vt + 8 }
}

# ---------------------------------------------------------------- меню
$script:menu = [System.Windows.Controls.ContextMenu]::new()
$script:menu.FontSize = 13
$script:menu.Background = New-Brush '#FAFFFFFF'
$script:menu.Foreground = New-Brush '#1A1D22'
$script:menu.BorderBrush = New-Brush '#C9CED6'

function New-CheckItem([string]$header, [bool]$checked) {
    $item = [System.Windows.Controls.MenuItem]::new()
    $item.Header = $header
    $item.IsCheckable = $true
    $item.IsChecked = $checked
    return $item
}

$script:miRegion = [System.Windows.Controls.MenuItem]::new()
$script:miRegion.Header = 'Город'
foreach ($region in $script:Regions) {
    $title = if ($null -eq $region.Offset) { $region.Label } else { $region.Label + ' (UTC+' + $region.Offset + ')' }
    $item = New-CheckItem $title ($region.Key -eq [string]$script:settings.region)
    $item.Tag = $region.Key
    $item.Add_Click({
            param($sender, $eventArgs)
            $script:settings.region = [string]$sender.Tag
            $picked = Find-Region $script:settings.region
            if ($picked) { $script:regionEntry = $picked }
            foreach ($child in $script:miRegion.Items) {
                if ($child -is [System.Windows.Controls.MenuItem]) {
                    $child.IsChecked = ([string]$child.Tag -eq [string]$script:settings.region)
                }
            }
            Update-Clock
            Save-Settings
        })
    $script:miRegion.Items.Add($item) | Out-Null
}

$script:miTop = New-CheckItem 'Поверх всех окон' ([bool]$script:settings.topmost)
$script:miTop.ToolTip = 'Снять — виджет ляжет на рабочий стол и появится в панели задач'
$script:miTop.Add_Click({
        $script:settings.topmost = [bool]$script:miTop.IsChecked
        $script:win.Topmost = [bool]$script:settings.topmost
        $script:win.ShowInTaskbar = -not [bool]$script:settings.topmost
        Save-Settings
    })

$script:miSec = New-CheckItem 'Показывать секунды' ([bool]$script:settings.seconds)
$script:miSec.Add_Click({
        $script:settings.seconds = [bool]$script:miSec.IsChecked
        Update-Clock
        Save-Settings
    })

$script:mi12 = New-CheckItem '12-часовой формат' ([bool]$script:settings.hour12)
$script:mi12.Add_Click({
        $script:settings.hour12 = [bool]$script:mi12.IsChecked
        Update-Clock
        Save-Settings
    })

$script:miSize = [System.Windows.Controls.MenuItem]::new()
$script:miSize.Header = 'Размер'
$sizeOptions = @(
    @{ Title = 'Маленький'; Value = 0.82 },
    @{ Title = 'Средний'; Value = 1.0 },
    @{ Title = 'Большой'; Value = 1.28 }
)
foreach ($opt in $sizeOptions) {
    $item = New-CheckItem $opt.Title ([math]::Abs([double]$script:settings.scale - $opt.Value) -lt 0.01)
    $item.Tag = $opt.Value
    $item.Add_Click({
            param($sender, $eventArgs)
            $script:settings.scale = [double]$sender.Tag
            foreach ($child in $script:miSize.Items) {
                if ($child -is [System.Windows.Controls.MenuItem]) {
                    $child.IsChecked = ([math]::Abs([double]$child.Tag - [double]$script:settings.scale) -lt 0.01)
                }
            }
            Apply-Size
            Clamp-ToScreen
            Save-Settings
        })
    $script:miSize.Items.Add($item) | Out-Null
}

$script:miAuto = New-CheckItem 'Запускать при входе' (Test-ClockAutostart)
$script:miAuto.Add_Click({
        $enable = [bool]$script:miAuto.IsChecked
        try {
            Set-ClockAutostart -Enable $enable
        } catch {
            Write-ClockLog ('автозапуск: ' + $_.Exception.Message)
            $script:miAuto.IsChecked = -not $enable
        }
    })

$script:miReset = [System.Windows.Controls.MenuItem]::new()
$script:miReset.Header = 'Вернуть в угол'
$script:miReset.Add_Click({
        $script:settings.x = $null
        $script:settings.y = $null
        Set-DefaultPosition
        Save-Settings
    })

$script:miExit = [System.Windows.Controls.MenuItem]::new()
$script:miExit.Header = 'Выход'
$script:miExit.Add_Click({ $script:win.Close() })

$script:menu.Items.Add($script:miRegion) | Out-Null
$script:menu.Items.Add($script:miTop) | Out-Null
$script:menu.Items.Add($script:miSec) | Out-Null
$script:menu.Items.Add($script:mi12) | Out-Null
$script:menu.Items.Add($script:miSize) | Out-Null
$script:menu.Items.Add([System.Windows.Controls.Separator]::new()) | Out-Null
$script:menu.Items.Add($script:miAuto) | Out-Null
$script:menu.Items.Add($script:miReset) | Out-Null
$script:menu.Items.Add([System.Windows.Controls.Separator]::new()) | Out-Null
$script:menu.Items.Add($script:miExit) | Out-Null

# ---------------------------------------------------------------- события окна
$script:win.Add_MouseLeftButtonDown({
        param($sender, $eventArgs)
        try {
            $sender.DragMove()
        } catch {
            Write-ClockLog ('перетаскивание: ' + $_.Exception.Message)
        }
        $script:settings.x = [math]::Round($sender.Left)
        $script:settings.y = [math]::Round($sender.Top)
        Save-Settings
    })

$script:win.Add_MouseRightButtonUp({
        param($sender, $eventArgs)
        $script:miTop.IsChecked = [bool]$script:win.Topmost
        $script:miSec.IsChecked = [bool]$script:settings.seconds
        $script:mi12.IsChecked = [bool]$script:settings.hour12
        $script:miAuto.IsChecked = Test-ClockAutostart
        $script:menu.PlacementTarget = $script:win
        $script:menu.IsOpen = $true
    })

$script:win.Add_Closed({
        if ($script:timer) { $script:timer.Stop() }
        if ($Preview) { return }

        $script:settings.x = [math]::Round($script:win.Left)
        $script:settings.y = [math]::Round($script:win.Top)
        Save-Settings

        # Чужой clock.pid (например, от работающего экземпляра) не удаляем.
        try {
            $raw = [string](Get-Content -LiteralPath $script:ClockPid -Raw -ErrorAction SilentlyContinue)
            if ($raw.Trim() -eq [string]$PID) {
                Remove-Item -LiteralPath $script:ClockPid -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    })

$script:timer = [System.Windows.Threading.DispatcherTimer]::new()
$script:timer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:timer.Add_Tick({ Update-Clock })

# ---------------------------------------------------------------- старт
Apply-Size
Update-Clock
Restore-Position
Clamp-ToScreen

if ($Preview) {
    $script:win.Show()
    $script:win.UpdateLayout()
    Update-Clock
    $script:win.UpdateLayout()

    $pxW = [int][math]::Ceiling($script:win.ActualWidth)
    $pxH = [int][math]::Ceiling($script:win.ActualHeight)
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap -ArgumentList @(
        $pxW, $pxH, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($script:win)

    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $dir = Split-Path -Parent $Preview
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $stream = [System.IO.File]::Open($Preview, [System.IO.FileMode]::Create)
    try { $enc.Save($stream) } finally { $stream.Dispose() }
    $script:win.Close()

    if (-not (Test-Path -LiteralPath $Preview)) { exit 1 }
    return
}

# PID пишется со временем старта: по нему видно, что процесс — всё ещё виджет.
try {
    $startTicks = (Get-Process -Id $PID).StartTime.Ticks
    $stamp = '{0}|{1}' -f $PID, $startTicks
    [System.IO.File]::WriteAllText($script:ClockPid, $stamp, (New-Object System.Text.UTF8Encoding($false)))
} catch {
    # Без файла виджет живёт, но установщик его не найдёт — это в журнале.
    Write-ClockLog ('clock.pid не записан: ' + $_.Exception.Message)
}

$app = [System.Windows.Application]::new()
$app.ShutdownMode = [System.Windows.ShutdownMode]::OnMainWindowClose
$script:timer.Start()
$app.Run($script:win)
