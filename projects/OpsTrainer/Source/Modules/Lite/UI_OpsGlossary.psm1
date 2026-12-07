# UI_OpsGlossary.psm1   (LITE TIER)
#
# General > Glossary: every technical term with what it stands for, what it is
# and why it matters. Type to narrow the list (wildcards work).

function New-OpsGlossaryView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page, [Parameter(Mandatory)] $App)
    $s = Get-OpsStyle
    $g = Get-OpsGlossary -App $App
    $st = @{ App = $App; Page = $Page; Entries = @($g.Entries | Sort-Object -Property { ([string]$_.Term).ToLowerInvariant() }); Stale = $true }
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Top'; $bar.Height = 42; $bar.WrapContents = $false
    $find = New-Object System.Windows.Forms.Label; $find.Text = 'Find a term:'; $find.AutoSize = $true; $find.Margin = New-Object System.Windows.Forms.Padding(0, 10, 4, 0)
    $box = New-Object System.Windows.Forms.TextBox; $box.Width = 240; $box.Margin = New-Object System.Windows.Forms.Padding(0, 6, 10, 0)
    $count = New-Object System.Windows.Forms.Label; $count.AutoSize = $true; $count.ForeColor = $s.Muted; $count.Margin = New-Object System.Windows.Forms.Padding(0, 10, 0, 0)
    $bar.Controls.AddRange(@($find, $box, $count))
    $reader = New-OpsReader -App $App
    $Page.Controls.Add((New-OpsPadPanel -Content $reader -Pad 16))
    $Page.Controls.Add($bar)
    $st.Reader = $reader; $st.Count = $count
    $st.Filter = Register-ListFilter -App $App -TextBox $box -OnFilter {
        param($Regex, $Text)
        $rows = @(Select-FilterMatch -Items $st.Entries -Regex $Regex -Property 'Term', 'StandsFor', 'What', 'Why')
        $doc = New-OpsRtf -Accent (Get-OpsAccent 'GEN')
        $doc.H1('Glossary')
        $doc.Muted('Underlined words anywhere in Ops Trainer have these explanations - rest the mouse on them. Add your own terms to Config\Glossary.json.')
        foreach ($e in $rows) {
            $t = [string]$e.Term
            if ($e.StandsFor -and [string]$e.StandsFor -ne $t) { $t += '  -  ' + [string]$e.StandsFor }
            $doc.H3($t)
            $doc.P([string]$e.What)
            if ($e.Why) { $doc.Muted("Why it matters: $($e.Why)") }
        }
        $st.Reader.Rtf = $doc.Text()
        $st.Count.Text = "$($rows.Count) of $($st.Entries.Count) terms"
    }.GetNewClosure()
    $Page.Add_VisibleChanged({ if ($Page.Visible -and $st.Stale) { $st.Stale = $false; & $st.Filter.Apply } }.GetNewClosure())
}
