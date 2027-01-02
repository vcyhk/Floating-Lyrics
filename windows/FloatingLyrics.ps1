# Floating Lyrics: live Spotify lyrics, floating over the desktop or in a normal window.
#   Song + position : Windows media sessions (no Spotify login or API key)
#   Lyrics          : https://lrclib.net (receives title, artist, album, duration)
# Window layouts are in the ui folder, which must stay next to this file.
# Runs on Windows PowerShell 5.1. Keep this file ASCII: 5.1 misreads UTF-8 without a BOM.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Net.Http, System.Windows.Forms, System.Drawing

$script:Note = [string][char]0x266A
$script:SettingsPath = Join-Path $PSScriptRoot 'settings.json'

# ---------- Lyrics ----------

# Turns "[01:23.45]text" lines into sorted objects with Time (seconds) and Text.
function ConvertFrom-Lrc([string]$Lrc) {
    $lines = foreach ($raw in $Lrc -split "`r?`n") {
        $stamps = [regex]::Matches($raw, '\[(\d+):(\d+(?:\.\d+)?)\]')
        if ($stamps.Count -eq 0) { continue }
        $text = ($raw -replace '\[\d+:\d+(?:\.\d+)?\]', '').Trim()
        foreach ($m in $stamps) {
            [pscustomobject]@{
                Time = 60 * [int]$m.Groups[1].Value + [double]$m.Groups[2].Value
                Text = $text
            }
        }
    }
    , @($lines | Sort-Object Time)
}

# Index of the line being sung at $Seconds, or -1 before the first line.
function Get-LineIndex($Lines, [double]$Seconds) {
    $index = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i].Time -gt $Seconds) { break }
        $index = $i
    }
    $index
}

# Removes suffixes such as " - Remastered 2011" or "(feat. X)" that hurt matching.
function Get-CleanTitle([string]$Title) {
    $clean = $Title -replace '\s+-\s+.*\b(remaster\w*|version|edit|mix|live|mono|stereo)\b.*$', ''
    $clean = $clean -replace '\s*[\(\[](feat\b|ft\b|with\b|.*remaster).*?[\)\]]', ''
    if ($clean.Trim()) { $clean.Trim() } else { $Title }
}

# Best search hit: has synced lyrics and is within 5 s of the song's length.
function Select-LyricsMatch($Results, [double]$Duration) {
    @($Results) |
        Where-Object { $_.syncedLyrics -and [math]::Abs($_.duration - $Duration) -le 5 } |
        Sort-Object { [math]::Abs($_.duration - $Duration) } |
        Select-Object -First 1
}

function Start-Lookup([string]$Stage) {
    $t = $script:state.Track
    $e = { param($s) [Uri]::EscapeDataString([string]$s) }
    if ($Stage -eq 'exact') {
        $url = 'https://lrclib.net/api/get?track_name={0}&artist_name={1}&album_name={2}&duration={3}' -f `
            (& $e $t.Title), (& $e $t.Artist), (& $e $t.Album), [int]$script:state.Duration
    } else {
        $url = 'https://lrclib.net/api/search?track_name={0}&artist_name={1}' -f `
            (& $e (Get-CleanTitle $t.Title)), (& $e $t.Artist)
    }
    $script:state.Stage = $Stage
    $script:state.Request = $script:http.GetStringAsync($url)
}

function Complete-Lookup {
    $s = $script:state
    $task = $s.Request
    $s.Request = $null

    $found = $null
    if ($task.Status -eq 'RanToCompletion') {
        $json = $task.Result | ConvertFrom-Json
        if ($s.Stage -eq 'exact') { $found = $json } else { $found = Select-LyricsMatch $json $s.Duration }
    } elseif (-not ($s.Stage -eq 'exact' -and "$($task.Exception)" -match '404')) {
        # Offline or service trouble, not "song unknown": try again shortly.
        $s.Status = "Can't reach the lyrics service, retrying..."
        $s.LookupAt = [DateTime]::UtcNow.AddSeconds(15)
        return
    }

    if ($found.syncedLyrics) {
        $s.Lines = ConvertFrom-Lrc $found.syncedLyrics
        # What the display scrolls through: the title, then every line (a note where nothing is sung).
        $s.Texts = @("$Note $($s.Track.Title)") + @($s.Lines | ForEach-Object { if ($_.Text) { $_.Text } else { $Note } })
        $s.Status = ''
    } elseif ($found.instrumental) {
        $s.Status = 'Instrumental'
    } elseif ($s.Stage -eq 'exact') {
        Start-Lookup 'search'
    } else {
        $s.Status = 'No synced lyrics for this song'
    }
}

# ---------- Spotify, through Windows media sessions ----------

$script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

function ConvertTo-Task($Operation, [type]$ResultType) {
    $script:asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
}

function Update-Spotify {
    $s = $script:state
    $session = @($script:manager.GetSessions()) |
        Where-Object { $_.SourceAppUserModelId -like '*Spotify*' } | Select-Object -First 1
    if (-not $session) {
        $s.Track = $null; $s.Lines = @(); $s.Request = $null; $s.LookupAt = $null
        $s.PropsTask = $null; $s.Playing = $false
        return
    }

    $s.Playing = "$($session.GetPlaybackInfo().PlaybackStatus)" -eq 'Playing'
    $timeline = $session.GetTimelineProperties()
    $s.Position = $timeline.Position.TotalSeconds
    $s.PositionAt = $timeline.LastUpdatedTime.UtcDateTime
    $s.Duration = $timeline.EndTime.TotalSeconds

    if ($s.PropsTask -and $s.PropsTask.IsCompleted) {
        if ($s.PropsTask.Status -eq 'RanToCompletion' -and $s.PropsTask.Result.Title) {
            $p = $s.PropsTask.Result
            $key = "$($p.Title)|$($p.Artist)|$($p.AlbumTitle)"
            if (-not $s.Track -or $s.Track.Key -ne $key) {
                $s.Track = [pscustomobject]@{ Key = $key; Title = $p.Title; Artist = $p.Artist; Album = $p.AlbumTitle }
                $s.Lines = @()
                $s.Request = $null
                $s.Status = 'Looking for lyrics...'
                # The title changes slightly before the duration does, so let it settle.
                $s.LookupAt = [DateTime]::UtcNow.AddSeconds(1)
            }
        }
        $s.PropsTask = $null
    }
    if (-not $s.PropsTask) {
        $s.PropsTask = ConvertTo-Task $session.TryGetMediaPropertiesAsync() ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
    }
}

# Spotify reports its position only now and then; fill in the time since.
function Get-Position {
    $s = $script:state
    $seconds = $s.Position + $script:look.Offset
    if ($s.Playing) { $seconds += ([DateTime]::UtcNow - $s.PositionAt).TotalSeconds }
    $seconds
}

# ---------- Look ----------

# Everything the settings window offers. Add a row here and it shows up there, is saved and is checked on load.
# Zero is the wording for 0. Rows with Floating only matter to the floating widget.
$script:LookOptions = @(
    @{ Page = 'Layout'; Group = 'Lines'; Key = 'LinesBefore'; Label = 'Earlier lines';  Kind = 'number'; Default = 1; Min = 0; Max = 5;  Zero = 'None'; Floating = $true }
    @{ Page = 'Layout'; Group = 'Lines'; Key = 'LinesAfter';  Label = 'Upcoming lines'; Kind = 'number'; Default = 3; Min = 0; Max = 10; Zero = 'None'; Floating = $true }
    @{ Page = 'Layout'; Group = 'Timing'; Key = 'Offset';     Label = 'Lyrics appear';  Kind = 'number'; Default = 0; Min = -5; Max = 5; Step = 0.25; Zero = 'On time' }

    @{ Page = 'Text'; Group = 'Font';   Key = 'FontFamily'; Label = 'Typeface';     Kind = 'font';   Default = 'Segoe UI' }
    @{ Page = 'Text'; Group = 'Font';   Key = 'FontSize';   Label = 'Size';         Kind = 'number'; Default = 28; Min = 14; Max = 80 }
    @{ Page = 'Text'; Group = 'Colors'; Key = 'TextColor';  Label = 'Current line'; Kind = 'color';  Default = '#FFFFFF' }
    @{ Page = 'Text'; Group = 'Colors'; Key = 'NextColor';  Label = 'Other lines';  Kind = 'color';  Default = '#B4B5B8' }

    @{ Page = 'Effects'; Group = 'Outline'; Key = 'OutlineSize';  Label = 'Thickness'; Kind = 'number'; Default = 0; Min = 0; Max = 8; Zero = 'Off' }
    @{ Page = 'Effects'; Group = 'Outline'; Key = 'OutlineColor'; Label = 'Color';     Kind = 'color';  Default = '#000000' }
    @{ Page = 'Effects'; Group = 'Shadow';  Key = 'ShadowSize';   Label = 'Size';      Kind = 'number'; Default = 0; Min = 0; Max = 20; Zero = 'Off' }
    @{ Page = 'Effects'; Group = 'Shadow';  Key = 'ShadowColor';  Label = 'Color';     Kind = 'color';  Default = '#000000' }

    @{ Page = 'Background'; Group = 'Fill';   Key = 'BackColor';    Label = 'Color';     Kind = 'color';  Default = '#101014' }
    @{ Page = 'Background'; Group = 'Fill';   Key = 'BackOpacity';  Label = 'Opacity';   Kind = 'number'; Default = 70; Min = 0; Max = 100; Unit = '%'; Zero = 'Off'; Floating = $true }
    @{ Page = 'Background'; Group = 'Fill';   Key = 'CornerRadius'; Label = 'Roundness'; Kind = 'number'; Default = 16; Min = 0; Max = 60; Zero = 'Square'; Floating = $true }
    @{ Page = 'Background'; Group = 'Border'; Key = 'BorderSize';   Label = 'Thickness'; Kind = 'number'; Default = 0; Min = 0; Max = 12; Zero = 'Off'; Floating = $true }
    @{ Page = 'Background'; Group = 'Border'; Key = 'BorderColor';  Label = 'Color';     Kind = 'color';  Default = '#FFFFFF'; Floating = $true }
)

# One-click styles. Anything a theme leaves out goes back to its default, except the font and layout.
$script:Themes = [ordered]@{
    'Classic'   = @{}
    'Text only' = @{ BackOpacity = 0; ShadowSize = 8; NextColor = '#E4E6EA' }
    'Karaoke'   = @{ BackOpacity = 0; OutlineSize = 3; OutlineColor = '#14213D'; TextColor = '#FFD166'; NextColor = '#FFFFFF' }
    'Paper'     = @{ BackColor = '#FBF7EE'; BackOpacity = 95; TextColor = '#22201C'; NextColor = '#8A8378'; CornerRadius = 6 }
    'Neon'      = @{ BackColor = '#14102B'; BackOpacity = 80; TextColor = '#FF8AD8'; NextColor = '#9C93DB'; ShadowSize = 14; ShadowColor = '#FF2FB3'; BorderSize = 2; BorderColor = '#FF8AD8'; CornerRadius = 24 }
    'Forest'    = @{ BackColor = '#0F2E2A'; BackOpacity = 88; TextColor = '#C9F5DF'; NextColor = '#74AE9C'; CornerRadius = 40 }
}

function Test-LookValue($Option, $Value) {
    switch ($Option.Kind) {
        'font'   { $Value -is [string] -and $Value -ne '' }
        'color'  { $Value -is [string] -and $Value -match '^#[0-9A-Fa-f]{6}$' }
        'number' { $Value -is [ValueType] -and $Value -ge $Option.Min -and $Value -le $Option.Max }
    }
}

function Get-DefaultLook {
    $look = @{}
    foreach ($o in $script:LookOptions) { $look[$o.Key] = $o.Default }
    $look
}

function Set-Theme($Theme) {
    foreach ($o in $script:LookOptions) {
        if ($o.Page -eq 'Layout' -or $o.Group -eq 'Font') { continue }
        $script:look[$o.Key] = if ($Theme.ContainsKey($o.Key)) { $Theme[$o.Key] } else { $o.Default }
    }
    Update-Look
}

# Typed on purpose: [math]::Min(1, 0.4) picks the whole-number version and returns 0.
function Limit([double]$Value, [double]$Min, [double]$Max) { [math]::Max($Min, [math]::Min($Max, $Value)) }

function New-Brush([string]$Color, [double]$Percent = 100) {
    $c = [System.Windows.Media.ColorConverter]::ConvertFromString($Color)
    $c.A = [byte](255 * $Percent / 100)
    New-Object System.Windows.Media.SolidColorBrush $c
}

# Applies the look to whichever window is open.
function Update-Look {
    $l = $script:look
    if ($script:mode -eq 'floating') {
        $script:panel.Background = New-Brush $l.BackColor $l.BackOpacity
        $script:panel.CornerRadius = New-Object System.Windows.CornerRadius $l.CornerRadius
        $script:panel.BorderThickness = New-Object System.Windows.Thickness $l.BorderSize
        $script:panel.BorderBrush = $l.BorderColor
    } else {
        $script:window.Background = $l.BackColor
        $script:window.Foreground = $l.NextColor
    }
    $script:textLayer.Effect = if ($l.ShadowSize -gt 0) {
        New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{
            BlurRadius = $l.ShadowSize; ShadowDepth = $l.ShadowSize / 4
            Color = [System.Windows.Media.ColorConverter]::ConvertFromString($l.ShadowColor)
        }
    }
    Update-Text
}

function Set-Look([string]$Key, $Value) {
    $option = $script:LookOptions | Where-Object { $_.Key -eq $Key }
    if ($option.Kind -eq 'number') { $Value = Limit $Value $option.Min $option.Max }
    $before = Get-NaturalHeight
    $script:look[$Key] = $Value
    # More lines or bigger text needs a bigger box.
    if ($Key -in 'LinesBefore', 'LinesAfter', 'FontSize') { Resize-FloatingBox ((Get-NaturalHeight) / $before) }
    Update-Look
}

# ---------- Drawing the lyrics ----------

$script:OtherScale = 0.62    # size of the other lines relative to the current one
$script:PadX = 28
$script:PadY = 12

function New-TextLayout([string]$Text, [double]$Size, [bool]$Bold, [double]$Width) {
    $weight = if ($Bold) { [System.Windows.FontWeights]::SemiBold } else { [System.Windows.FontWeights]::Normal }
    $face = New-Object System.Windows.Media.Typeface -ArgumentList `
        (New-Object System.Windows.Media.FontFamily $script:look.FontFamily),
        ([System.Windows.FontStyles]::Normal), $weight, ([System.Windows.FontStretches]::Normal)
    $layout = New-Object System.Windows.Media.FormattedText -ArgumentList `
        $Text, ([cultureinfo]::CurrentUICulture), ([System.Windows.FlowDirection]::LeftToRight),
        $face, $Size, ([System.Windows.Media.Brushes]::White), 1.0
    $layout.MaxTextWidth = $Width    # 0 means no limit
    $layout.TextAlignment = 'Center'
    $layout
}

# Heights of the current row and of any other row, gap included, at full size.
function Get-RowHeights {
    $line = $script:look.FontSize * (New-Object System.Windows.Media.FontFamily $script:look.FontFamily).LineSpacing
    @{ Current = $line; Other = $line * $script:OtherScale + 0.22 * $script:look.FontSize }
}

# Height at which the floating box shows all its lines at full size.
function Get-NaturalHeight([int]$Before = $script:look.LinesBefore, [int]$After = $script:look.LinesAfter) {
    $h = Get-RowHeights
    2 * ($script:PadY + $script:look.BorderSize) + $h.Current + ($Before + $After) * $h.Other
}

# Floating: a fixed number of equal rows, so nothing jumps from line to line.
# If the box is too small all rows shrink alike; a line that is too long shrinks on its own.
function Get-FixedRows([double]$Width, [double]$Height) {
    $v = $script:view
    $before = if ($v.IsMessage) { 0 } else { $script:look.LinesBefore }
    $after = if ($v.IsMessage) { 1 } else { $script:look.LinesAfter }
    $h = Get-RowHeights
    $natural = $h.Current + ($before + $after) * $h.Other
    $scale = [math]::Min(1.0, $Height / $natural)
    $y = ($Height - $natural * $scale) / 2

    for ($k = -$before; $k -le $after; $k++) {
        $rowHeight = $scale * $(if ($k -eq 0) { $h.Current } else { $h.Other })
        $i = $v.Index + $k
        if ($i -ge 0 -and $i -lt $v.Texts.Count) {
            $size = $script:look.FontSize * $scale * $(if ($k -eq 0) { 1 } else { $script:OtherScale })
            $layout = New-TextLayout $v.Texts[$i] $size ($k -eq 0) 0
            $over = $layout.WidthIncludingTrailingWhitespace / $Width
            if ($over -gt 1) {
                # Up to twice too long: one smaller line. Beyond that: two lines at half size.
                $layout = New-TextLayout $v.Texts[$i] ($size * [math]::Max(0.5, 0.98 / $over)) ($k -eq 0) $Width
                $layout.MaxLineCount = if ($over -lt 1.96) { 1 } else { 2 }
                $layout.Trimming = 'CharacterEllipsis'
            } else {
                $layout.MaxTextWidth = $Width
            }
            @{ Index = $i; Layout = $layout; Y = $y + ($rowHeight - $layout.Height) / 2 }
        }
        $y += $rowHeight
    }
}

# Window mode: full-size text that wraps, current line in the middle, as many others as fit.
function Get-FlowingRows([double]$Width, [double]$Height) {
    $v = $script:view
    $gap = 0.5 * $script:look.FontSize
    $otherSize = $script:look.FontSize * $script:OtherScale
    $current = New-TextLayout $v.Texts[$v.Index] $script:look.FontSize $true $Width
    $middle = ($Height - $current.Height) / 2
    @{ Index = $v.Index; Layout = $current; Y = $middle }

    $y = $middle
    for ($i = $v.Index - 1; $i -ge 0 -and $y -gt 0; $i--) {
        $layout = New-TextLayout $v.Texts[$i] $otherSize $false $Width
        $y -= $gap + $layout.Height
        @{ Index = $i; Layout = $layout; Y = $y }
    }
    $y = $middle + $current.Height + $gap
    for ($i = $v.Index + 1; $i -lt $v.Texts.Count -and $y -lt $Height; $i++) {
        $layout = New-TextLayout $v.Texts[$i] $otherSize $false $Width
        @{ Index = $i; Layout = $layout; Y = $y }
        $y += $layout.Height + $gap
    }
}

function Update-Text {
    $l = $script:look
    $border = if ($script:mode -eq 'floating') { $l.BorderSize } else { 0 }
    $padX = $script:PadX + $border
    $padY = $script:PadY + $border
    $width = $script:textLayer.ActualWidth - 2 * $padX
    $height = $script:textLayer.ActualHeight - 2 * $padY
    if ($width -le 0 -or $height -le 0) { return }

    $rows = @(if ($script:mode -eq 'floating') { Get-FixedRows $width $height } else { Get-FlowingRows $width $height })
    $script:rowCenters = @{}
    for ($n = 0; $n -lt $rows.Count; $n++) {
        if ($n -eq $script:rowShapes.Count) {
            $new = @{ Outline = (New-Object System.Windows.Shapes.Path); Fill = (New-Object System.Windows.Shapes.Path) }
            $new.Outline.StrokeLineJoin = 'Round'
            $null = $script:textRows.Children.Add($new.Outline)
            $null = $script:textRows.Children.Add($new.Fill)
            $null = $script:rowShapes.Add($new)
        }
        $row = $rows[$n]
        $shape = $script:rowShapes[$n]
        $distance = [math]::Abs($row.Index - $script:view.Index)
        $letters = $row.Layout.BuildGeometry((New-Object System.Windows.Point $padX, ($padY + $row.Y)))
        $shape.Fill.Data = $letters
        $shape.Fill.Fill = if ($distance -eq 0) { $l.TextColor } else { $l.NextColor }
        $shape.Outline.Data = if ($l.OutlineSize -gt 0) { $letters }
        # Half of a stroke is hidden behind the letters, so draw it twice as wide.
        $shape.Outline.StrokeThickness = 2 * $l.OutlineSize * $(if ($distance -eq 0) { 1 } else { $script:OtherScale })
        $shape.Outline.Stroke = $l.OutlineColor
        # Lines further from the current one fade out.
        $shape.Fill.Opacity = [math]::Max(0.35, 1 - 0.13 * [math]::Max(0, $distance - 1))
        $shape.Outline.Opacity = $shape.Fill.Opacity
        $script:rowCenters[$row.Index] = $row.Y + $row.Layout.Height / 2
    }
    for ($n = $rows.Count; $n -lt $script:rowShapes.Count; $n++) {
        $script:rowShapes[$n].Fill.Data = $null
        $script:rowShapes[$n].Outline.Data = $null
    }
}

function Show-View([string[]]$Texts, [int]$Index, [bool]$IsMessage) {
    $v = $script:view
    $sameTexts = ($v.Texts -join "`n") -ceq ($Texts -join "`n")
    if ($sameTexts -and $v.Index -eq $Index -and $v.IsMessage -eq $IsMessage) { return }
    $oldCenters = $script:rowCenters
    $script:view = @{ Texts = $Texts; Index = $Index; IsMessage = $IsMessage }
    Update-Text

    # Scroll to the new line instead of jumping, unless Windows animations are off.
    if ($sameTexts -and $oldCenters.ContainsKey($Index) -and $script:rowCenters.ContainsKey($Index) -and
        [System.Windows.SystemParameters]::ClientAreaAnimation) {
        $slide = New-Object System.Windows.Media.Animation.DoubleAnimation -ArgumentList `
            ([double]($oldCenters[$Index] - $script:rowCenters[$Index])), 0.0,
            (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(280)))
        $slide.EasingFunction = New-Object System.Windows.Media.Animation.CubicEase
        $script:textRows.RenderTransform.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $slide)
    }
}

function Update-Display {
    $s = $script:state
    # Dim while paused, except when choosing colors.
    $dimmed = if ($script:mode -eq 'floating') { $script:window } else { $script:textLayer }
    $dimmed.Opacity = if ($s.Playing -or -not $s.Track -or $script:settingsWindow) { 1 } else { 0.55 }

    if (-not $s.Track) {
        Show-View @("$Note Waiting for Spotify", 'Play a song to begin') 0 $true
    } elseif ($s.Lines.Count -eq 0) {
        Show-View @("$Note $($s.Track.Title)", "$($s.Track.Artist)  -  $($s.Status)") 0 $true
    } else {
        Show-View $s.Texts ((Get-LineIndex $s.Lines (Get-Position)) + 1) $false
    }
    if ($script:mode -eq 'window') {
        $title = if ($s.Track) { "$($s.Track.Title) - $($s.Track.Artist)" } else { 'Floating Lyrics' }
        if ($script:window.Title -cne $title) { $script:window.Title = $title }
    }
}

# ---------- Lyrics window, floating or normal ----------

$script:MinWidth = 240
$script:MinHeight = 50

function Import-Ui([string]$Name) {
    [System.Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot "ui\$Name.xaml")))
}

# The usable part of the monitor that holds this spot, in WPF units.
function Get-WorkArea([double]$X, [double]$Y) {
    $perUnit = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width / [System.Windows.SystemParameters]::PrimaryScreenWidth
    $a = [System.Windows.Forms.Screen]::FromPoint((New-Object System.Drawing.Point ([int]($X * $perUnit)), ([int]($Y * $perUnit)))).WorkingArea
    New-Object System.Windows.Rect ($a.X / $perUnit), ($a.Y / $perUnit), ($a.Width / $perUnit), ($a.Height / $perUnit)
}

# Changes the floating box's height, keeping its bottom edge in place while there is room above.
function Resize-FloatingBox([double]$Ratio) {
    Save-Place
    $p = $script:place.floating
    $height = [math]::Max([double]$script:MinHeight, $p.Height * $Ratio)
    if ($null -ne $p.Top) {
        $area = Get-WorkArea ($p.Left + $p.Width / 2) ($p.Top + $p.Height / 2)
        $p.Top = [math]::Max($area.Top, $p.Top + $p.Height - $height)
    }
    $p.Height = $height
    if ($script:mode -eq 'floating' -and $script:window) {
        $script:window.Top = $p.Top
        $script:window.Height = $p.Height
    }
}

# Remembers where the open window is.
function Save-Place {
    $w = $script:window
    if (-not $w) { return }
    $bounds = if ($w.WindowState -eq 'Normal') { New-Object System.Windows.Rect $w.Left, $w.Top, $w.Width, $w.Height } else { $w.RestoreBounds }
    $script:place[$w.Tag] = @{ Left = $bounds.Left; Top = $bounds.Top; Width = $bounds.Width; Height = $bounds.Height }
}

# Puts the window where it was last time, or at its usual spot if that is off screen now.
function Restore-Place {
    $p = $script:place[$script:mode]
    $w = $script:window
    $w.Width = $p.Width
    $w.Height = $p.Height
    $area = [System.Windows.SystemParameters]::WorkArea
    $w.Left = $area.Left + ($area.Width - $p.Width) / 2
    $w.Top = if ($script:mode -eq 'floating') { $area.Bottom - 24 - $p.Height } else { $area.Top + [math]::Max(0.0, ($area.Height - $p.Height) / 2) }
    if ($null -eq $p.Left -or $null -eq $p.Top) { return }

    $near = Get-WorkArea ($p.Left + $p.Width / 2) ($p.Top + $p.Height / 2)
    if ($p.Left + $p.Width - 100 -gt $near.Left -and $p.Left + 100 -lt $near.Right -and
        $p.Top -ge $near.Top - 10 -and $p.Top + 40 -lt $near.Bottom + 60) {
        $w.Left = $p.Left
        $w.Top = $p.Top
    }
}

function Resize-Widget([string]$Edge, [double]$Dx, [double]$Dy) {
    $w = $script:window
    if ($Edge -match 'Left') {
        $width = [math]::Max([double]$script:MinWidth, $w.Width - $Dx)
        $w.Left += $w.Width - $width
        $w.Width = $width
    } elseif ($Edge -match 'Right') {
        $w.Width = [math]::Max([double]$script:MinWidth, $w.Width + $Dx)
    }
    if ($Edge -match 'Top') {
        $height = [math]::Max([double]$script:MinHeight, $w.Height - $Dy)
        $w.Top += $w.Height - $height
        $w.Height = $height
    } elseif ($Edge -match 'Bottom') {
        $w.Height = [math]::Max([double]$script:MinHeight, $w.Height + $Dy)
    }
}

function Set-Hovered([bool]$Hovered) {
    $script:hovered = $Hovered
    $script:hitArea.Background = if ($Hovered) { '#01000000' } else { $null }
    $script:hoverFrame.Visibility = if ($Hovered) { 'Visible' } else { 'Hidden' }
}

# An empty window gets no mouse events, so look at the pointer instead of waiting to be told.
function Update-Hover {
    if ($script:mode -ne 'floating' -or [System.Windows.Input.Mouse]::Captured) { return }
    $mouse = [System.Windows.Forms.Cursor]::Position
    $p = $script:window.PointFromScreen((New-Object System.Windows.Point $mouse.X, $mouse.Y))
    $inside = $p.X -ge 0 -and $p.Y -ge 0 -and $p.X -lt $script:window.ActualWidth -and $p.Y -lt $script:window.ActualHeight
    if ($inside -ne $script:hovered) { Set-Hovered $inside }
}

function New-AppIcon {
    $visual = New-Object System.Windows.Media.DrawingVisual
    $dc = $visual.RenderOpen()
    $dc.DrawRoundedRectangle((New-Brush '#191A20'), $null, (New-Object System.Windows.Rect 0, 0, 64, 64), 14, 14)
    $bar = New-Brush '#FFB454'
    $dim = New-Brush '#6B6F7C'
    $dc.DrawRoundedRectangle($dim, $null, (New-Object System.Windows.Rect 18, 14, 28, 6), 3, 3)
    $dc.DrawRoundedRectangle($bar, $null, (New-Object System.Windows.Rect 10, 27, 44, 10), 5, 5)
    $dc.DrawRoundedRectangle($dim, $null, (New-Object System.Windows.Rect 18, 44, 28, 6), 3, 3)
    $dc.Close()
    $icon = New-Object System.Windows.Media.Imaging.RenderTargetBitmap 64, 64, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
    $icon.Render($visual)
    $icon
}

function Add-MenuItem($Menu, [string]$Header, [scriptblock]$Action) {
    $item = New-Object System.Windows.Controls.MenuItem
    $item.Header = $Header
    $item.Add_Click($Action)
    $null = $Menu.Items.Add($item)
}

function New-LyricsWindow {
    $floating = $script:mode -eq 'floating'
    $w = Import-Ui $(if ($floating) { 'FloatingWindow' } else { 'NormalWindow' })
    $w.Resources.MergedDictionaries.Add($script:theme)
    $w.Tag = $script:mode
    $w.Icon = $script:icon

    $script:window = $w
    $script:panel = $w.FindName('Panel')
    $script:textLayer = $w.FindName('TextLayer')
    $script:textRows = $w.FindName('TextRows')
    $script:rowShapes = New-Object System.Collections.ArrayList
    $script:rowCenters = @{}
    Restore-Place

    if ($floating) {
        $script:hitArea = $w.FindName('HitArea')
        $script:hoverFrame = $w.FindName('HoverFrame')
        $script:hovered = $false
        $w.Add_MouseLeftButtonDown({ $script:window.DragMove(); Save-Settings })
        foreach ($grip in $w.FindName('Grips').Children) {
            $grip.Add_DragDelta({ param($sender, $e) Resize-Widget $sender.Tag $e.HorizontalChange $e.VerticalChange })
            $grip.Add_DragCompleted({ Save-Settings })
        }
    } else {
        $w.FindName('SettingsButton').Add_Click({ Show-Settings })
        $w.FindName('MinimizeButton').Add_Click({ $script:window.WindowState = 'Minimized' })
        $w.FindName('MaximizeButton').Add_Click({ $script:window.WindowState = if ($script:window.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' } })
        $w.FindName('CloseButton').Add_Click({ $script:window.Close() })
        $w.Add_StateChanged({
            # Windows hangs a maximized window slightly over the screen edges.
            $max = $script:window.WindowState -eq 'Maximized'
            $script:panel.Margin = if ($max) { 7 } else { 0 }
            $script:window.FindName('MaximizeButton').Content = [string][char]$(if ($max) { 0xE923 } else { 0xE922 })
        })
    }

    $w.Add_MouseWheel({
        param($sender, $e)
        Set-Look 'FontSize' ($script:look.FontSize + [math]::Sign($e.Delta) * 2)
        Update-SettingsPage
    })
    $script:textLayer.Add_SizeChanged({ Update-Text; Update-Preview })
    $w.Add_Closing({ Save-Settings })

    $menu = New-Object System.Windows.Controls.ContextMenu
    Add-MenuItem $menu 'Settings...' { Show-Settings }
    if ($floating) { Add-MenuItem $menu 'Switch to a normal window' { Set-Mode 'window' } }
    else { Add-MenuItem $menu 'Switch to floating' { Set-Mode 'floating' } }
    $null = $menu.Items.Add((New-Object System.Windows.Controls.Separator))
    Add-MenuItem $menu 'Show lyrics 0.25 s earlier' { Set-Look 'Offset' ($script:look.Offset + 0.25); Update-SettingsPage }
    Add-MenuItem $menu 'Show lyrics 0.25 s later' { Set-Look 'Offset' ($script:look.Offset - 0.25); Update-SettingsPage }
    $null = $menu.Items.Add((New-Object System.Windows.Controls.Separator))
    Add-MenuItem $menu 'Quit' { $script:window.Close() }
    $w.ContextMenu = $menu
    Update-Look
}

# A see-through window can't turn into a normal one, so close it and let the main loop open the other kind.
function Set-Mode([string]$Mode) {
    if ($Mode -eq $script:mode) { return }
    $script:nextMode = $Mode
    $script:reopenSettings = [bool]$script:settingsWindow
    $script:window.Close()
}

# ---------- Settings window ----------

$script:Pages = @(
    @{ Name = 'Layout';     Icon = 0xE7F4 }
    @{ Name = 'Themes';     Icon = 0xE790 }
    @{ Name = 'Text';       Icon = 0xE8D2 }
    @{ Name = 'Effects';    Icon = 0xE706 }
    @{ Name = 'Background'; Icon = 0xE81E }
)
$script:Palette = '#FFFFFF', '#D9DCE3', '#9A9EAA', '#5B5F6B', '#2A2C34', '#101014', '#000000', '#FBF7EE',
                  '#FF6B6B', '#FF9F5A', '#FFD166', '#C8E26A', '#5DD39E', '#4CC9F0', '#5B8DEF', '#A78BFA',
                  '#FF8AD8', '#7A1F2B', '#7A4A12', '#1F5B3A', '#0F2E2A', '#14213D', '#1E3A5F', '#14102B'

function New-Label([string]$Text) {
    New-Object System.Windows.Controls.TextBlock -Property @{ Text = $Text; VerticalAlignment = 'Center' }
}

function Format-LookNumber($Option, [double]$Value) {
    if ($Value -eq 0 -and $Option.Zero) { return $Option.Zero }
    if ($Option.Key -eq 'Offset') { return '{0:0.00} s {1}' -f [math]::Abs($Value), $(if ($Value -gt 0) { 'early' } else { 'late' }) }
    "$Value$($Option.Unit)"
}

function New-NumberEditor($Option) {
    $dock = New-Object System.Windows.Controls.DockPanel
    $readout = New-Label (Format-LookNumber $Option $script:look[$Option.Key])
    $readout.Width = 76
    $readout.TextAlignment = 'Right'
    [System.Windows.Controls.DockPanel]::SetDock($readout, 'Right')
    $step = if ($Option.Step) { $Option.Step } else { 1 }
    $slider = New-Object System.Windows.Controls.Slider -Property @{
        Minimum = $Option.Min; Maximum = $Option.Max; Value = $script:look[$Option.Key]
        TickFrequency = $step; IsSnapToTickEnabled = $true; SmallChange = $step; LargeChange = $step
        Tag = @{ Option = $Option; Readout = $readout }
    }
    $slider.Add_ValueChanged({
        param($sender)
        $option = $sender.Tag.Option
        $sender.Tag.Readout.Text = Format-LookNumber $option $sender.Value
        Set-Look $option.Key $sender.Value
    })
    $null = $dock.Children.Add($readout)
    $null = $dock.Children.Add($slider)
    $slider, $dock
}

# Opens a small palette under a color swatch. Choices go through the text box next to it.
function Show-Palette($Swatch) {
    $popup = New-Object System.Windows.Controls.Primitives.Popup -Property @{
        PlacementTarget = $Swatch; Placement = 'Bottom'; VerticalOffset = 6; StaysOpen = $false; AllowsTransparency = $true
    }
    $popup.Resources.MergedDictionaries.Add($script:theme)
    $script:openPalette = @{ Popup = $popup; Box = $Swatch.Tag }
    $grid = New-Object System.Windows.Controls.Primitives.UniformGrid -Property @{ Columns = 8; Margin = '0,0,0,8' }
    foreach ($color in $script:Palette) {
        $choice = New-Object System.Windows.Controls.Button -Property @{
            Style = $script:theme['Swatch']; Background = $color; Width = 28; Height = 28; Margin = 2; Tag = $color; ToolTip = $color
        }
        $choice.Add_Click({ param($sender) $script:openPalette.Popup.IsOpen = $false; $script:openPalette.Box.Text = $sender.Tag })
        $null = $grid.Children.Add($choice)
    }
    $more = New-Object System.Windows.Controls.Button -Property @{ Content = 'More colors...'; Background = $script:theme['FieldHover'] }
    $more.Add_Click({
        $script:openPalette.Popup.IsOpen = $false
        $dialog = New-Object System.Windows.Forms.ColorDialog -Property @{
            FullOpen = $true; Color = [System.Drawing.ColorTranslator]::FromHtml($script:look[$script:openPalette.Box.Tag.Key])
        }
        if ($dialog.ShowDialog() -eq 'OK') {
            $script:openPalette.Box.Text = '#{0:X2}{1:X2}{2:X2}' -f $dialog.Color.R, $dialog.Color.G, $dialog.Color.B
        }
        $dialog.Dispose()
    })
    $stack = New-Object System.Windows.Controls.StackPanel
    $null = $stack.Children.Add($grid)
    $null = $stack.Children.Add($more)
    $popup.Child = New-Object System.Windows.Controls.Border -Property @{
        Background = $script:theme['Field']; BorderBrush = $script:theme['Line']; BorderThickness = 1; CornerRadius = 8; Padding = 8; Child = $stack
    }
    $popup.IsOpen = $true
}

function New-ColorEditor($Option) {
    $dock = New-Object System.Windows.Controls.DockPanel
    $box = New-Object System.Windows.Controls.TextBox -Property @{ Text = $script:look[$Option.Key]; Width = 92; Height = 30; MaxLength = 7 }
    [System.Windows.Controls.DockPanel]::SetDock($box, 'Right')
    $swatch = New-Object System.Windows.Controls.Button -Property @{
        Style = $script:theme['Swatch']; Background = $script:look[$Option.Key]; Height = 30; Margin = '0,0,10,0'
        ToolTip = 'Choose a color'; Tag = $box
    }
    [System.Windows.Automation.AutomationProperties]::SetName($swatch, "Choose $($Option.Group) $($Option.Label)")
    $box.Tag = @{ Key = $Option.Key; Swatch = $swatch }

    $box.Add_TextChanged({
        param($sender)
        if ($sender.Text -notmatch '^#?([0-9A-Fa-f]{6})$') { return }
        $color = '#' + $Matches[1].ToUpper()
        $sender.Tag.Swatch.Background = $color
        Set-Look $sender.Tag.Key $color
    })
    # Anything half-typed goes back to the color in use.
    $box.Add_LostFocus({ param($sender) $sender.Text = $script:look[$sender.Tag.Key] })
    $swatch.Add_Click({ param($sender) Show-Palette $sender })
    $null = $dock.Children.Add($box)
    $null = $dock.Children.Add($swatch)
    $box, $dock
}

function New-FontEditor($Option) {
    if (-not $script:fontNames) {
        $script:fontNames = [string[]]@([System.Windows.Media.Fonts]::SystemFontFamilies | ForEach-Object Source | Sort-Object)
    }
    $combo = New-Object System.Windows.Controls.ComboBox -Property @{
        ItemsSource = $script:fontNames; SelectedItem = $script:look[$Option.Key]; Tag = $Option.Key; Height = 32
    }
    $combo.Add_SelectionChanged({ param($sender) Set-Look $sender.Tag ([string]$sender.SelectedItem) })
    $combo, $combo
}

function Add-Row($Page, [string]$Label, $Content, [double]$Height = 34) {
    $text = New-Label $Label
    $text.Width = 128
    $row = New-Object System.Windows.Controls.DockPanel -Property @{ Height = $Height; Margin = '0,3,0,3' }
    $null = $row.Children.Add($text)
    $null = $row.Children.Add($Content)
    $null = $Page.Children.Add($row)
    $row
}

function Add-Heading($Page, [string]$Text) {
    $heading = New-Label $Text
    $heading.FontWeight = 'SemiBold'
    $heading.FontSize = 14
    $heading.Margin = '0,16,0,6'
    $null = $Page.Children.Add($heading)
}

function Add-Note($Page, [string]$Text) {
    $note = New-Label $Text
    $note.TextWrapping = 'Wrap'
    $note.Foreground = $script:theme['Muted']
    $note.Margin = '0,4,0,2'
    $null = $Page.Children.Add($note)
}

function Add-ModeSwitch($Page) {
    Add-Heading $Page 'Window'
    $segments = New-Object System.Windows.Controls.Primitives.UniformGrid -Property @{ Rows = 1 }
    foreach ($m in @('floating', 'Floating'), @('window', 'Normal window')) {
        $segment = New-Object System.Windows.Controls.RadioButton -Property @{
            Style = $script:theme['Segment']; Content = $m[1]; Tag = $m[0]; IsChecked = ($script:mode -eq $m[0]); GroupName = 'Mode'
        }
        # Wait for the click to finish: switching closes this very window.
        $segment.Add_Checked({ param($sender) $script:wantedMode = $sender.Tag; $null = $sender.Dispatcher.BeginInvoke([action]{ Set-Mode $script:wantedMode }) })
        $null = $segments.Children.Add($segment)
    }
    $null = Add-Row $Page 'Show lyrics as' (New-Object System.Windows.Controls.Border -Property @{
        Background = $script:theme['Field']; CornerRadius = 7; Padding = 2; Child = $segments
    })
    Add-Note $Page $(if ($script:mode -eq 'floating') { 'Floating stays on top of other windows. Drag it to move it, or drag an edge to resize it.' }
                     else { 'A normal window fills up with as many lines as fit, so make it taller to see more.' })
}

function New-ThemeCard([string]$Name, $Theme) {
    $l = Get-DefaultLook
    foreach ($key in $Theme.Keys) { $l[$key] = $Theme[$key] }

    $canvas = New-Object System.Windows.Controls.Canvas
    $y = 12
    foreach ($line in @('Current line', 17, $true, $l.TextColor), @('and the next', 11, $false, $l.NextColor)) {
        $layout = New-TextLayout $line[0] $line[1] $line[2] 132
        $letters = $layout.BuildGeometry((New-Object System.Windows.Point 0, $y))
        $y += $layout.Height + 1
        if ($l.OutlineSize) {
            $null = $canvas.Children.Add((New-Object System.Windows.Shapes.Path -Property @{ Data = $letters; Stroke = $l.OutlineColor; StrokeThickness = $l.OutlineSize; StrokeLineJoin = 'Round' }))
        }
        $null = $canvas.Children.Add((New-Object System.Windows.Shapes.Path -Property @{ Data = $letters; Fill = $line[3] }))
    }
    if ($l.ShadowSize) {
        $canvas.Effect = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{
            BlurRadius = $l.ShadowSize * 0.7; ShadowDepth = $l.ShadowSize / 6; Color = [System.Windows.Media.ColorConverter]::ConvertFromString($l.ShadowColor)
        }
    }
    $box = New-Object System.Windows.Controls.Border -Property @{
        Margin = 8; Child = $canvas; Background = (New-Brush $l.BackColor $l.BackOpacity)
        CornerRadius = [math]::Min(24.0, $l.CornerRadius * 0.6); BorderBrush = $l.BorderColor; BorderThickness = $l.BorderSize
    }
    $card = New-Object System.Windows.Controls.Button -Property @{ Style = $script:theme['Swatch']; Height = 84; Width = 150; Content = $box; Background = '#5C7A99'; Tag = $Theme }
    [System.Windows.Automation.AutomationProperties]::SetName($card, "$Name theme")
    $card.Add_Click({ param($sender) Set-Theme $sender.Tag })
    $caption = New-Label $Name
    $caption.Margin = '2,6,0,0'
    $stack = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = '0,0,12,14' }
    $null = $stack.Children.Add($card)
    $null = $stack.Children.Add($caption)
    $stack
}

# Rebuilds the page on show, so it always matches the current look.
function Update-SettingsPage {
    if (-not $script:settingsWindow) { return }
    $page = $script:settingsWindow.FindName('Page')
    $page.Children.Clear()
    $name = $script:settingsPage

    if ($name -eq 'Themes') {
        Add-Heading $page 'Themes'
        $cards = New-Object System.Windows.Controls.WrapPanel
        foreach ($theme in $script:Themes.GetEnumerator()) { $null = $cards.Children.Add((New-ThemeCard $theme.Key $theme.Value)) }
        $null = $page.Children.Add($cards)
        return
    }
    if ($name -eq 'Layout') { Add-ModeSwitch $page }

    $group = ''
    $hasDisabled = $false
    foreach ($option in $script:LookOptions) {
        if ($option.Page -ne $name) { continue }
        if ($option.Group -ne $group) {
            $group = $option.Group
            Add-Heading $page $group
        }
        # Each editor returns the control itself and the element that holds it.
        $control, $holder = switch ($option.Kind) {
            'font'   { New-FontEditor $option }
            'number' { New-NumberEditor $option }
            'color'  { New-ColorEditor $option }
        }
        [System.Windows.Automation.AutomationProperties]::SetName($control, "$group $($option.Label)")
        $row = Add-Row $page $option.Label $holder
        if ($option.Floating -and $script:mode -ne 'floating') {
            $row.IsEnabled = $false
            $row.Opacity = 0.35
            $hasDisabled = $true
        }
    }
    if ($hasDisabled) { Add-Note $page 'Greyed-out options only apply to the floating widget.' }
}

# Mirrors the lyrics window into the preview strip.
function Update-Preview {
    if (-not $script:settingsWindow) { return }
    $w = $script:textLayer.ActualWidth
    $h = $script:textLayer.ActualHeight
    if ($w -le 0 -or $h -le 0) { return }
    $source = if ($script:mode -eq 'floating') { $script:panel, $script:textLayer } else { , $script:textLayer }
    $view = New-Object System.Windows.Rect 0, 0, $w, $h
    if ($script:mode -eq 'window') {
        # A whole window would be tiny in the strip: show the part around the current line.
        $partWidth = [math]::Min(620.0, $w)
        $part = [math]::Min($h, $partWidth * 130 / 480)
        $titleBar = [System.Windows.Media.VisualTreeHelper]::GetOffset($script:textLayer).Y
        $view = New-Object System.Windows.Rect (($w - $partWidth) / 2), ($titleBar + ($h - $part) / 2), $partWidth, $part
    }
    $group = New-Object System.Windows.Controls.Grid
    foreach ($element in $source) {
        $brush = New-Object System.Windows.Media.VisualBrush $element -Property @{ ViewboxUnits = 'Absolute'; Viewbox = $view; Stretch = 'Uniform' }
        $null = $group.Children.Add((New-Object System.Windows.Shapes.Rectangle -Property @{ Fill = $brush }))
    }
    $holder = $script:settingsWindow.FindName('Preview')
    $holder.Child = $group
    $holder.Background = if ($script:mode -eq 'window') { $script:look.BackColor }
}

# Next to the lyrics when there is room, so changes stay visible; otherwise centered on that screen.
function Set-SettingsPlace($Settings) {
    $w = $script:window
    $area = Get-WorkArea ($w.Left + $w.ActualWidth / 2) ($w.Top + $w.ActualHeight / 2)
    $midX = $w.Left + ($w.ActualWidth - $Settings.Width) / 2
    $midX = [math]::Max($area.Left, [math]::Min($area.Right - $Settings.Width, $midX))
    $midY = $area.Top + ($area.Height - $Settings.Height) / 2
    $spots = @(
        @($midX, ($w.Top - $Settings.Height - 16)), @($midX, ($w.Top + $w.ActualHeight + 16)),
        @(($w.Left + $w.ActualWidth + 16), $midY), @(($w.Left - $Settings.Width - 16), $midY),
        @(($area.Left + ($area.Width - $Settings.Width) / 2), $midY)
    )
    foreach ($spot in $spots) {
        $Settings.Left = $spot[0]
        $Settings.Top = $spot[1]
        if ($spot[0] -ge $area.Left -and $spot[1] -ge $area.Top -and
            $spot[0] + $Settings.Width -le $area.Right -and $spot[1] + $Settings.Height -le $area.Bottom) { break }
    }
}

function Show-Settings {
    if ($script:settingsWindow) { $null = $script:settingsWindow.Activate(); return }
    $s = Import-Ui 'SettingsWindow'
    $s.Resources.MergedDictionaries.Add($script:theme)
    $s.Owner = $script:window
    $s.Icon = $script:icon
    $script:settingsWindow = $s
    foreach ($p in $script:Pages) {
        $item = New-Object System.Windows.Controls.RadioButton -Property @{
            Style = $script:theme['NavItem']; Content = $p.Name; Tag = [string][char]$p.Icon; IsChecked = ($p.Name -eq $script:settingsPage); GroupName = 'Nav'
        }
        $item.Add_Checked({ param($sender) $script:settingsPage = $sender.Content; Update-SettingsPage })
        $null = $s.FindName('Nav').Children.Add($item)
    }
    $s.FindName('ResetButton').Add_Click({
        $defaults = Get-DefaultLook
        Set-Look 'FontSize' $defaults.FontSize
        $script:look.FontFamily = $defaults.FontFamily
        Set-Theme @{}
        Update-SettingsPage
        Update-Preview
    })
    $s.FindName('CloseButton').Add_Click({ $script:settingsWindow.Close() })
    # Not raised when the lyrics window closes and takes this one along; that path saves by itself.
    $s.Add_Closing({ Save-Settings; $script:settingsWindow = $null })
    Update-SettingsPage
    Update-Preview
    Set-SettingsPlace $s
    $s.Show()
}

# ---------- Saving and starting ----------

function Save-Settings {
    Save-Place
    $f = $script:place.floating
    $n = $script:place.window
    $data = [ordered]@{
        Mode = $script:mode
        Left = $f.Left; Top = $f.Top; Width = $f.Width; Height = $f.Height
        WindowLeft = $n.Left; WindowTop = $n.Top; WindowWidth = $n.Width; WindowHeight = $n.Height
    }
    foreach ($o in $script:LookOptions) { $data[$o.Key] = $script:look[$o.Key] }
    $data | ConvertTo-Json | Out-File $script:SettingsPath -Encoding utf8
}

# Reads settings.json; anything missing or invalid keeps its default.
function Restore-Settings {
    $script:look = Get-DefaultLook
    $script:mode = 'floating'
    $saved = $null
    if (Test-Path $script:SettingsPath) {
        try { $saved = Get-Content $script:SettingsPath -Raw | ConvertFrom-Json } catch { $script:state.LastError = $_ }
    }
    foreach ($o in $script:LookOptions) {
        $value = $saved.($o.Key)
        if (Test-LookValue $o $value) { $script:look[$o.Key] = $value }
    }
    if ($saved.Mode -eq 'window') { $script:mode = 'window' }

    $script:place = @{
        floating = @{ Left = $saved.Left; Top = $saved.Top; Width = 900; Height = (Get-NaturalHeight) }
        window   = @{ Left = $saved.WindowLeft; Top = $saved.WindowTop; Width = 520; Height = 640 }
    }
    if ($saved.Width -ge $script:MinWidth) { $script:place.floating.Width = $saved.Width }
    if ($saved.WindowWidth -ge 280) { $script:place.window.Width = $saved.WindowWidth }
    if ($saved.WindowHeight -ge 200) { $script:place.window.Height = $saved.WindowHeight }
    if ($saved.Height -ge $script:MinHeight) {
        $script:place.floating.Height = $saved.Height
        # Saved by the version that always showed two lines: make room for the extra ones.
        if ($null -eq $saved.LinesBefore) { Resize-FloatingBox ((Get-NaturalHeight) / (Get-NaturalHeight 0 1)) }
    }
}

function Initialize-App {
    # Gives the widget its own taskbar button and icon instead of PowerShell's. Must come before any window.
    Add-Type -Namespace FloatingLyrics -Name Shell -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);'
    $null = [FloatingLyrics.Shell]::SetCurrentProcessExplicitAppUserModelID('FloatingLyrics')

    $script:state = @{
        Track = $null; Lines = @(); Texts = @(); Status = ''; Playing = $false
        Position = 0.0; PositionAt = [DateTime]::UtcNow; Duration = 0.0
        PropsTask = $null; Request = $null; Stage = ''; LookupAt = $null
        NextPoll = [DateTime]::MinValue; LastError = $null
    }
    $script:view = @{ Texts = @("$Note Waiting for Spotify", 'Play a song to begin'); Index = 0; IsMessage = $true }
    $script:window = $null
    $script:settingsWindow = $null
    $script:settingsPage = 'Layout'
    $script:nextMode = $null
    $script:reopenSettings = $false
    $script:theme = Import-Ui 'Theme'
    $script:icon = New-AppIcon

    $script:http = New-Object System.Net.Http.HttpClient
    $script:http.Timeout = [TimeSpan]::FromSeconds(20)
    $null = $script:http.DefaultRequestHeaders.UserAgent.TryParseAdd('FloatingLyrics/1.0')

    $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    $script:manager = (ConvertTo-Task $managerType::RequestAsync() $managerType).Result
    Restore-Settings

    $script:timer = New-Object System.Windows.Threading.DispatcherTimer
    $script:timer.Interval = [TimeSpan]::FromMilliseconds(100)
    $script:timer.Add_Tick({
        $s = $script:state
        try {
            $now = [DateTime]::UtcNow
            if ($now -ge $s.NextPoll) { $s.NextPoll = $now.AddMilliseconds(500); Update-Spotify }
            if ($s.LookupAt -and $now -ge $s.LookupAt) { $s.LookupAt = $null; Start-Lookup 'exact' }
            if ($s.Request -and $s.Request.IsCompleted) { Complete-Lookup }
            Update-Display
            Update-Hover
        } catch {
            # Spotify closing mid-read lands here; the next tick recovers.
            $s.LastError = $_
        }
    })
}

# Shows the lyrics window until it is closed for good; switching modes opens the other kind.
function Start-App {
    $script:timer.Start()
    do {
        $script:nextMode = $null
        New-LyricsWindow
        if ($script:reopenSettings) { $script:window.Add_ContentRendered({ if ($script:reopenSettings) { $script:reopenSettings = $false; Show-Settings } }) }
        $null = $script:window.ShowDialog()
        $script:settingsWindow = $null
        $script:window = $null
        if ($script:nextMode) { $script:mode = $script:nextMode; Save-Settings }
    } while ($script:nextMode)
    $script:timer.Stop()
}

# Dot-sourcing (". .\FloatingLyrics.ps1") loads the functions without opening the window.
if ($MyInvocation.InvocationName -eq '.') { return }

$isFirst = $false
$mutex = New-Object System.Threading.Mutex($true, 'FloatingLyricsWidget', [ref]$isFirst)
if (-not $isFirst) { return }
try {
    Initialize-App
    Start-App
} catch {
    # There is no visible console to show this in.
    $null = [System.Windows.MessageBox]::Show("Floating Lyrics couldn't start.`n`n$_", 'Floating Lyrics')
}
