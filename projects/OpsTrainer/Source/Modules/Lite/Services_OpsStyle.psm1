# Services_OpsStyle.psm1   (LITE TIER)
#
# Ops Trainer's own look - a calm "journal": warm paper background, dark brown
# text, one accent colour per technology, larger fonts - and the rich-text (RTF)
# builder every readable page uses (bold section titles, muted notes, aligned
# data, technical terms underlined for hover help).
#
#   Get-OpsStyle                       -> colours / fonts
#   Get-OpsAccent -Area AD|CM|CTX|VC|GEN
#   Set-OpsPageStyle -Page             paper background, body font
#   New-OpsButton -Text -App [-Accent] a flat, friendly button
#   Set-OpsGridStyle -Grid -Accent     airy grid
#   New-OpsReader -App                 a read-only RichTextBox with glossary hover
#   New-OpsRtf -Accent                 an RTF builder:
#       .H1(t) .H2(t) .H3(t) .P(t) .Muted(t) .Note(t, colour) .Label(label, value)
#       .Mono(lines) .Bullet(t) .Gap() .Text()            (prose gets glossary underlines)

$script:OpsStyle = @{
    Paper   = [System.Drawing.Color]::FromArgb(250, 247, 242)
    Card    = [System.Drawing.Color]::FromArgb(255, 254, 251)
    Ink     = [System.Drawing.Color]::FromArgb(47, 42, 37)
    Muted   = [System.Drawing.Color]::FromArgb(128, 118, 106)
    Line    = [System.Drawing.Color]::FromArgb(228, 220, 208)
    Select  = [System.Drawing.Color]::FromArgb(238, 230, 214)
    Green   = [System.Drawing.Color]::FromArgb(46, 125, 80)
    Orange  = [System.Drawing.Color]::FromArgb(176, 104, 30)
    Red     = [System.Drawing.Color]::FromArgb(170, 45, 40)
    Gloss   = [System.Drawing.Color]::FromArgb(140, 85, 20)
    Font    = 'Segoe UI'
    Size    = [single]10
    Mono    = 'Consolas'
}
$script:OpsAccents = @{
    AD  = [System.Drawing.Color]::FromArgb(52, 101, 164)
    CM  = [System.Drawing.Color]::FromArgb(56, 132, 84)
    CTX = [System.Drawing.Color]::FromArgb(33, 140, 128)
    VC  = [System.Drawing.Color]::FromArgb(116, 84, 160)
    GEN = [System.Drawing.Color]::FromArgb(170, 95, 35)
}

function Get-OpsStyle { return $script:OpsStyle }

function Get-OpsAccent {
    [CmdletBinding()]
    param([string]$Area = 'GEN')
    if ($script:OpsAccents.ContainsKey($Area)) { return $script:OpsAccents[$Area] }
    return $script:OpsAccents['GEN']
}

function New-OpsFont {
    [CmdletBinding()]
    param([single]$Size = 0, [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular, [string]$Name = '')
    if ($Size -le 0) { $Size = $script:OpsStyle.Size }
    if (-not $Name) { $Name = $script:OpsStyle.Font }
    return New-Object System.Drawing.Font($Name, $Size, $Style)
}

function Set-OpsPageStyle {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Page)
    $Page.BackColor = $script:OpsStyle.Paper
    $Page.ForeColor = $script:OpsStyle.Ink
    $Page.Font = New-OpsFont
}

function New-OpsButton {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string]$Text, $App, $Accent = $null, [switch]$Primary)
    if (-not $Accent) { $Accent = Get-OpsAccent 'GEN' }
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text; $b.AutoSize = $true; $b.FlatStyle = 'Flat'
    $b.MinimumSize = New-Object System.Drawing.Size(88, 30)
    $b.Padding = New-Object System.Windows.Forms.Padding(8, 0, 8, 0)
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 3, 8, 3)
    $b.Font = New-OpsFont
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $b.UseVisualStyleBackColor = $false
    if ($Primary) {
        $b.BackColor = $Accent; $b.ForeColor = [System.Drawing.Color]::White
        $b.FlatAppearance.BorderColor = $Accent
        $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb([Math]::Max(0, $Accent.R - 20), [Math]::Max(0, $Accent.G - 20), [Math]::Max(0, $Accent.B - 20))
    } else {
        $b.BackColor = $script:OpsStyle.Card; $b.ForeColor = $Accent
        $b.FlatAppearance.BorderColor = $script:OpsStyle.Line
        $b.FlatAppearance.MouseOverBackColor = $script:OpsStyle.Select
    }
    return $b
}

function Set-OpsGridStyle {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Grid, $Accent = $null)
    if (-not $Accent) { $Accent = Get-OpsAccent 'GEN' }
    $s = $script:OpsStyle
    $Grid.BackgroundColor = $s.Card; $Grid.BorderStyle = 'None'; $Grid.GridColor = $s.Line
    $Grid.CellBorderStyle = 'SingleHorizontal'
    $Grid.ColumnHeadersBorderStyle = 'None'
    $Grid.EnableHeadersVisualStyles = $false
    $Grid.ColumnHeadersDefaultCellStyle.BackColor = $s.Paper
    $Grid.ColumnHeadersDefaultCellStyle.ForeColor = $Accent
    $Grid.ColumnHeadersDefaultCellStyle.Font = New-OpsFont -Style Bold
    $Grid.ColumnHeadersDefaultCellStyle.Padding = New-Object System.Windows.Forms.Padding(4, 4, 4, 4)
    $Grid.ColumnHeadersHeightSizeMode = 'AutoSize'
    $Grid.DefaultCellStyle.Font = New-OpsFont
    $Grid.DefaultCellStyle.ForeColor = $s.Ink
    $Grid.DefaultCellStyle.BackColor = $s.Card
    $Grid.DefaultCellStyle.SelectionBackColor = $s.Select
    $Grid.DefaultCellStyle.SelectionForeColor = $s.Ink
    $Grid.DefaultCellStyle.Padding = New-Object System.Windows.Forms.Padding(4, 2, 4, 2)
    $Grid.AlternatingRowsDefaultCellStyle.BackColor = $s.Card
    $Grid.RowTemplate.Height = 28
    $Grid.ShowCellToolTips = $true
}

function New-OpsGridView {
    # A read-only grid in the journal style.
    [CmdletBinding()]
    param($Accent = $null)
    $g = New-Object System.Windows.Forms.DataGridView
    $g.Dock = 'Fill'
    $g.ReadOnly = $true; $g.AllowUserToAddRows = $false; $g.AllowUserToDeleteRows = $false
    $g.AllowUserToResizeRows = $false; $g.RowHeadersVisible = $false; $g.MultiSelect = $false
    $g.SelectionMode = 'FullRowSelect'; $g.AutoSizeColumnsMode = 'Fill'
    Set-OpsGridStyle -Grid $g -Accent $Accent
    return $g
}

function New-OpsReader {
    # Read-only rich text with glossary hover: every readable page uses it.
    [CmdletBinding()]
    param($App)
    $r = New-Object System.Windows.Forms.RichTextBox
    $r.ReadOnly = $true; $r.BorderStyle = 'None'; $r.BackColor = $script:OpsStyle.Card
    $r.ForeColor = $script:OpsStyle.Ink; $r.Font = New-OpsFont; $r.DetectUrls = $false
    $r.ScrollBars = 'Vertical'; $r.WordWrap = $true; $r.ShortcutsEnabled = $true
    $r.Cursor = [System.Windows.Forms.Cursors]::Arrow
    Register-OpsGlossaryHover -Control $r -App $App
    return $r
}

function New-OpsPadPanel {
    # A panel with a margin around its (Fill) content - keeps text off the edges.
    [CmdletBinding()]
    param($Content, [int]$Pad = 12, $Back = $null)
    $p = New-Object System.Windows.Forms.Panel
    $p.Dock = 'Fill'; $p.Padding = New-Object System.Windows.Forms.Padding($Pad, $Pad, $Pad, $Pad)
    $p.BackColor = $(if ($Back) { $Back } else { $script:OpsStyle.Card })
    if ($Content) { $Content.Dock = 'Fill'; $p.Controls.Add($Content) }
    return $p
}

# ---- RTF ------------------------------------------------------------------------------

function ConvertTo-OpsRtfText {
    # Plain text -> RTF-safe text (backslash, braces, line breaks, non-ASCII).
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Text)
    if (-not $Text) { return '' }
    $t = $Text.Replace('\', '\\').Replace('{', '\{').Replace('}', '\}')
    $t = [regex]::Replace($t, "`r?`n", '\line ')
    $t = $t.Replace("`t", '\tab ')
    if ($t -match '[^\x00-\x7F]') {
        $sb = New-Object System.Text.StringBuilder ($t.Length + 16)
        foreach ($ch in $t.ToCharArray()) {
            $c = [int]$ch
            if ($c -lt 128) { [void]$sb.Append($ch) }
            else { if ($c -gt 32767) { $c -= 65536 }; [void]$sb.Append('\u').Append($c).Append('?') }
        }
        $t = $sb.ToString()
    }
    return $t
}

function ConvertTo-OpsRtfProse {
    # Like ConvertTo-OpsRtfText, with glossary terms in the glossary colour, dotted underline.
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Text)
    if (-not $Text) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $pos = 0
    foreach ($m in (Find-OpsGlossaryTerms -Text $Text)) {
        if ($m.Index -gt $pos) { [void]$sb.Append((ConvertTo-OpsRtfText $Text.Substring($pos, $m.Index - $pos))) }
        [void]$sb.Append('{\uld\cf4 ').Append((ConvertTo-OpsRtfText $Text.Substring($m.Index, $m.Length))).Append('}')
        $pos = $m.Index + $m.Length
    }
    if ($pos -lt $Text.Length) { [void]$sb.Append((ConvertTo-OpsRtfText $Text.Substring($pos))) }
    return $sb.ToString()
}

function New-OpsRtf {
    [CmdletBinding()]
    param($Accent = $null)
    if (-not $Accent) { $Accent = Get-OpsAccent 'GEN' }
    $s = $script:OpsStyle
    $c = { param($col) '\red{0}\green{1}\blue{2};' -f $col.R, $col.G, $col.B }
    $head = '{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0\fnil Segoe UI;}{\f1\fmodern Consolas;}{\f2\fnil Segoe UI Semibold;}}' +
            '{\colortbl ;' + (& $c $s.Ink) + (& $c $s.Muted) + (& $c $Accent) + (& $c $s.Gloss) + (& $c $s.Green) + (& $c $s.Orange) + (& $c $s.Red) + '}' +
            '\viewkind4\uc1\pard\f0\fs20\cf1 '
    $b = [pscustomobject]@{ SB = (New-Object System.Text.StringBuilder($head)) }
    # colour numbers: 1 ink, 2 muted, 3 accent, 4 glossary, 5 green, 6 orange, 7 red
    $b | Add-Member ScriptMethod Raw { param($r) [void]$this.SB.Append($r) }
    $b | Add-Member ScriptMethod H1 { param($t) [void]$this.SB.Append('\pard\sb120\sa80\f2\fs34\cf3 ').Append((ConvertTo-OpsRtfProse $t)).Append('\f0\fs20\cf1\par ') }
    $b | Add-Member ScriptMethod H2 { param($t) [void]$this.SB.Append('\pard\sb300\sa40\f2\fs27\cf3 ').Append((ConvertTo-OpsRtfProse $t)).Append('\f0\fs20\cf1\par ') }
    $b | Add-Member ScriptMethod H3 { param($t) [void]$this.SB.Append('\pard\sb200\sa30\b\fs22\cf1 ').Append((ConvertTo-OpsRtfProse $t)).Append('\b0\fs20\par ') }
    $b | Add-Member ScriptMethod P { param($t) [void]$this.SB.Append('\pard\sa80\fs20\cf1 ').Append((ConvertTo-OpsRtfProse $t)).Append('\par ') }
    $b | Add-Member ScriptMethod Muted { param($t) [void]$this.SB.Append('\pard\sa60\i\fs19\cf2 ').Append((ConvertTo-OpsRtfProse $t)).Append('\i0\fs20\cf1\par ') }
    $b | Add-Member ScriptMethod Note { param($t, [int]$col = 5) [void]$this.SB.Append('\pard\sa60\fs18\cf' + $col + ' ').Append((ConvertTo-OpsRtfText $t)).Append('\fs20\cf1\par ') }
    $b | Add-Member ScriptMethod Label { param($l, $v) [void]$this.SB.Append('\pard\sa40\li240\b\cf2 ').Append((ConvertTo-OpsRtfText $l)).Append(':\b0\cf1  ').Append((ConvertTo-OpsRtfProse ([string]$v))).Append('\par ') }
    $b | Add-Member ScriptMethod Bullet { param($t) [void]$this.SB.Append('\pard\sa40\li360\fi-200\cf3\''95\cf1  ').Append((ConvertTo-OpsRtfProse $t)).Append('\par ') }
    $b | Add-Member ScriptMethod Mono { param($lines) [void]$this.SB.Append('\pard\sa0\li240\f1\fs18\cf1 ').Append((ConvertTo-OpsRtfText (@($lines) -join "`n"))).Append('\f0\fs20\par\pard\sa80\par ') }
    $b | Add-Member ScriptMethod Card { param($title, $text) [void]$this.SB.Append('\pard\sa20\li240\b\cf1 ').Append((ConvertTo-OpsRtfText $title)).Append('\b0\par\pard\sa60\li480\fs19\cf2 ').Append((ConvertTo-OpsRtfText $text)).Append('\fs20\cf1\par ') }
    $b | Add-Member ScriptMethod Gap { [void]$this.SB.Append('\pard\sa60\par ') }
    $b | Add-Member ScriptMethod Text { [void]$this.SB.Append('}'); $this.SB.ToString() }
    return $b
}
