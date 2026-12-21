# DoubleLeren (team): dagelijkse les. Gestart door Taakplanner (inloggen, ontgrendelen, elk half uur).
#   -Test          : niets opslaan, Esc sluit het venster
#   -LesBestand    : een specifieke les (JSON) tonen
#   -Snapshot map  : elke fase als PNG renderen en stoppen (voor controle)
#   -Opslaan       : met -Snapshot: de les ook echt afronden en opslaan (test van het opslaan)
#   -Thuis map     : andere map met config en geheim (tests)
#   -Datum         : niet meer gebruikt (was voor de halfjaarlijkse check, die de pop-up niet meer blokkeert)
param(
    [switch]$Test,
    [string]$LesBestand,
    [string]$Snapshot,
    [switch]$Opslaan,
    [int]$AutoSluit = 0,
    [string]$Thuis,
    [string]$Datum
)

$ErrorActionPreference = 'Stop'
foreach ($l in 'krypto', 'opslag', 'lid', 'geheim', 'client') { . (Join-Path $PSScriptRoot "lib\$l.ps1") }
if (-not $Thuis) { $Thuis = Get-DlThuis }
$StatusPad = Join-Path $Thuis 'status.json'
$FoutPad   = Join-Path $Thuis 'fouten.log'
$WachtMap  = Join-Path $Thuis 'wachtend'
$Utf8      = New-Object System.Text.UTF8Encoding($false)

function Lees-Json($pad) { [IO.File]::ReadAllText($pad, [Text.Encoding]::UTF8) | ConvertFrom-Json }
function Schrijf-Tekst($pad, $tekst) { [IO.File]::WriteAllText($pad, $tekst, $Utf8) }
function Log-Fout($tekst) {
    try { [IO.File]::AppendAllText($FoutPad, ("{0}  {1}`r`n" -f (Get-Date).ToString('s'), $tekst), $Utf8) } catch {}
}
# Status van vandaag op deze laptop: hoeveel lessen gedaan en (per dagdeel) of er is uitgesteld
function Schrijf-Status([int]$Aantal, [string]$UitstelSlot, [string]$UitstelTot) {
    $script:aantal = $Aantal
    Schrijf-Tekst $StatusPad ([pscustomobject]@{ datum = $vandaag; aantal = $Aantal; uitstelSlot = $UitstelSlot; uitstelTot = $UitstelTot } | ConvertTo-Json)
}
function Get-LogSoort([datetime]$D) { 'log-' + $D.ToString('yyyy-MM') }

# Resultaat versleuteld opslaan: zonder antwoord in het logboek, het antwoord apart in het privébestand
function Opslaan-Resultaat($C, $Regel, [string]$Antwoord) {
    $s = Get-DlEigenSleutels $C
    $soort = 'log-' + ([string]$Regel.datum).Substring(0, 7)
    $voegToe = {
        param($h)
        $lijst = @(); if ($h) { $lijst = @($h.regels) }
        if (-not ($lijst | Where-Object { $_.id -eq $Regel.id -and $_.datum -eq $Regel.datum })) { $lijst += [pscustomobject]$Regel }
        [ordered]@{ v = 1; regels = $lijst }
    }.GetNewClosure()
    Update-DlVersleuteld $C.data $C.id $soort $s $voegToe $C.id $C.prive $C.publiek | Out-Null
    if ($Antwoord) {
        # Antwoordensleutel komt uit je eigen privésleutel: niemand anders kan hem maken of vervangen
        $ak = Get-DlAk $C.prive
        $nieuw = [pscustomobject]@{ datum = $Regel.datum; id = $Regel.id; antwoord = $Antwoord }
        $voegAntwoord = {
            param($h)
            $l = @(); if ($h) { $l = @($h.antwoorden) }
            if (-not ($l | Where-Object { $_.id -eq $nieuw.id -and $_.datum -eq $nieuw.datum })) { $l += $nieuw }
            [ordered]@{ v = 1; antwoorden = $l }
        }.GetNewClosure()
        Update-DlVersleuteld $C.data $C.id 'prive' $ak $voegAntwoord $C.id $C.prive $C.publiek | Out-Null
    }
}

# Alleen gewone webadressen openen (geen file:, \\server\, ms-…: of andere schema's uit een gemanipuleerde les)
function Test-WebAdres([string]$U) {
    $uri = $null
    [Uri]::TryCreate($U, [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -eq 'https' -and -not $uri.IsUnc -and $U.Length -le 500
}

try {
    New-Item -ItemType Directory $Thuis -Force | Out-Null

    # Zichzelf bijwerken (hoogstens één keer per dag), alleen vanuit de geïnstalleerde map, nooit bij tests.
    # De nieuwe versie geldt vanaf de volgende start (de pop-up draait elk half uur).
    if (-not $Test -and -not $Snapshot -and -not $LesBestand -and $PSScriptRoot -like (Join-Path $Thuis 'programma*')) {
        try { . (Join-Path $PSScriptRoot 'lib\bijwerken.ps1'); if (Update-DlProgramma $Thuis) { Log-Fout 'Bijgewerkt naar de nieuwste versie (geldt vanaf de volgende start).' } }
        catch { Log-Fout "Bijwerken overgeslagen: $($_.Exception.Message)" }
    }

    # --- Moet de pop-up nu (nog) verschijnen? (lokaal, zonder iets te ontsleutelen) ---
    # Twee lessen per dag: één in de ochtend en één vanaf 12:30 (na de lunch). De reeks blijft per dag.
    $vandaag = (Get-Date).ToString('yyyy-MM-dd')
    $slot = if ((Get-Date).ToString('HH:mm') -ge '12:30') { 'middag' } else { 'ochtend' }
    $maxNu = if ($slot -eq 'middag') { 2 } else { 1 }
    $status = if (Test-Path $StatusPad) { Lees-Json $StatusPad } else { $null }
    $script:aantal = if ($status -and $status.datum -eq $vandaag) { [int]$status.aantal } elseif ($status -and $status.laatstVoltooid -eq $vandaag) { 1 } else { 0 }
    $uitstelSlot = if ($status -and $status.datum -eq $vandaag) { [string]$status.uitstelSlot } else { '' }
    $uitstelTot = if ($status -and $status.datum -eq $vandaag) { [string]$status.uitstelTot } else { '' }
    $script:uitstelGebruikt = ($uitstelSlot -eq $slot)
    if (-not $Test -and -not $Snapshot) {
        # In het weekend en op 25 december en 1 januari geen lessen; wel nog niet verstuurde resultaten versturen (zie verderop)
        $script:weekend = -not (Test-DlWerkdag $(if ($Datum) { [datetime]$Datum } else { Get-Date }))
        if ($script:weekend -and -not (Test-Path (Join-Path $WachtMap '*.dpapi'))) { exit }
        if ($script:aantal -ge $maxNu) { exit }
        if ($script:uitstelGebruikt -and $uitstelTot -and (Get-Date) -lt [datetime]$uitstelTot) { exit }
    }

    $nieuweMutex = $false
    $mutex = New-Object System.Threading.Mutex($true, 'Local\DoubleLerenTeam', [ref]$nieuweMutex)
    if (-not $nieuweMutex) { exit }

    $c = $null
    if (-not $LesBestand -or $Opslaan) {
        $c = Get-DlClient -Thuis $Thuis
        if (-not $c) { Log-Fout 'DoubleLeren is nog niet geïnstalleerd op deze laptop'; exit }
    }
    # Verplicht of vrijblijvend: live uit het organogram, zodat de beheerder het centraal kan omzetten
    $script:vrijblijvend = $false
    if ($c) {
        $leren = 'verplicht'
        try { $org = Read-DlBeheer $c.data 'organisatie.json' $c.vertrouwd; if ($org.leden.($c.id).leren -eq 'optioneel') { $leren = 'optioneel' } } catch {}
        if ($leren -eq 'optioneel') {
            if ($c.cfg.lessen -eq $false -and -not $Test -and -not $Snapshot) { exit }     # koos geen lessen
            $script:vrijblijvend = $true
        }
    }

    # Eerder niet verstuurde resultaten (bijv. offline) alsnog versturen
    $verstuurd = 0
    if ($c -and (Test-Path $WachtMap)) {
        foreach ($f in Get-ChildItem $WachtMap -Filter *.dpapi | Sort-Object Name) {
            try { $w = Read-DlGeheim $f.FullName; Opslaan-Resultaat $c $w.regel $w.antwoord; Remove-Item $f.FullName; $verstuurd++ }
            catch { Log-Fout "Wachtend resultaat nog niet verstuurd: $($_.Exception.Message)" }
        }
    }

    # --- Het hele logboek (alle maanden): gedaan vandaag, reeks, scorebord, al gemaakte lessen ---
    $logs = @()
    if ($c) {
        try {
            $s = Get-DlEigenSleutels $c
            foreach ($b in @(Get-DlOpslagLijst $c.data "data/$($c.id)" | Where-Object { $_ -match '^log-\d{4}-\d{2}\.enc$' })) {
                try { $r = Read-DlVersleuteld $c.data $c.id ($b -replace '\.enc$', '') $s $c.publiek; if ($r) { $logs += @($r.obj.regels) } }
                catch { Log-Fout "Logboek $b overgeslagen: $($_.Exception.Message)" }
            }
        } catch {
            Log-Fout "Logboek lezen mislukt (offline of nog niet goedgekeurd?): $($_.Exception.Message)"
            if (-not $Test -and -not $Snapshot) { exit }
        }
    }
    # Eigen profiel één keer lezen: halfjaarcheck, werkdagen en scorebord-zichtbaarheid. Lukt dat niet, dan geen
    # halfjaarcheck en geen scorebord (zichtbaarheid onbekend: nooit per ongeluk iemand zichtbaar maken).
    $script:profiel = $null; $script:profielGelezen = $false
    if ($c -and $s) { try { $pr = Read-DlVersleuteld $c.data $c.id 'profiel' $s $c.publiek; if ($pr) { $script:profiel = $pr.obj }; $script:profielGelezen = $true } catch { Log-Fout "Profiel lezen mislukt: $($_.Exception.Message)" } }
    $script:werkdagen = if ($script:profiel) { $script:profiel.werkdagen } else { $null }

    # Weekend: na het versturen alleen het scorebord bijwerken, zodat je reeks maandagochtend klopt; geen les
    if ($script:weekend -and -not $Test -and -not $Snapshot) {
        if ($verstuurd -and $script:profielGelezen) {
            try { Write-DlScorebord $c @($logs) (-not ($script:profiel -and $script:profiel.scorebord -eq $false)) (Get-Date) '' $null $script:werkdagen }
            catch { Log-Fout "Scorebord bijwerken (weekend) mislukt: $($_.Exception.Message)" }
        }
        exit
    }
    $gedaanVandaag = @($logs | Where-Object { "$($_.datum)".StartsWith($vandaag) }).Count
    if (-not $Test -and -not $Snapshot -and $gedaanVandaag -ge $maxNu) {
        Schrijf-Status $gedaanVandaag $uitstelSlot $uitstelTot; exit     # al gedaan op een andere laptop of de website
    }
    if ($gedaanVandaag -gt $script:aantal) { $script:aantal = $gedaanVandaag }

    # Halfjaarlijkse check: geen blokkade meer; de website herinnert eraan en de leidinggevende ziet wie te laat is

    # --- Les kiezen: eerste uit je wachtrij die je nog niet deed, anders uit de gedeelde lessenpool ---
    if ($LesBestand) { $les = Lees-Json (Resolve-Path $LesBestand).Path }
    else {
        # Een les komt nooit twee keer: alle maanden van het logboek tellen mee
        $gedaan = @($logs | ForEach-Object { $_.id })
        $w = Read-DlVersleuteld $c.data $c.id 'wachtrij' $s $c.publiek
        # Lessen die na feedback uit de roulatie zijn gehaald ('actief': false) worden overgeslagen
        $les = $null
        foreach ($lesId in @(@($(if ($w) { @($w.obj.lessen) }) | Where-Object { $_ -and $gedaan -notcontains $_ }) | Select-Object -First 5)) {
            $l = Read-DlJson $c.app "lessen/$lesId.json"
            if (-not $l) { Log-Fout "Les $lesId staat niet in de lessenpool"; continue }
            if ($l.actief -ne $false) { $les = $l; break }
        }
        if (-not $les) {
            # Uit de gedeelde pool alleen lessen van vakken die je leert (zelfde regel als de website): je keuze uit je
            # skilllijstbestand, anders je eigen vak uit het organogram. Vak van een les: 'cro:1.2.3' = cro, kale id's = standaardvak.
            $inst = Read-DlJson $c.app 'instellingen.json'; $standaard = [string]$inst.vakgebied
            $mijn = @()
            try { $mxV = Read-DlVersleuteld $c.data $c.id 'matrix' $s $c.publiek; if ($mxV -and $mxV.obj.vakken) { $mijn = @($mxV.obj.vakken.PSObject.Properties | Where-Object { @(1, 2, 3) -contains [int]$_.Value } | ForEach-Object { $_.Name }) } } catch {}
            if (-not $mijn.Count) { $mijn = @($(if ($org -and $org.leden.($c.id).vak) { [string]$org.leden.($c.id).vak } else { $standaard })) }
            $lesVak = { param($l) $m = @($l.matrix | Where-Object { "$_" -like '*:*' })[0]; if ($m) { "$m".Split(':')[0] } else { $standaard } }
            # Geen les met de case van een andere cel (generator-instructies, 'Cel'): cel uit het organogram, anders die van je project
            $mijnCel = ''
            if ($org) { $lid = $org.leden.($c.id); $mijnCel = if ($lid.cel) { [string]$lid.cel } elseif ($lid.project) { [string](@($org.cellen | Where-Object { @($_.projecten | Where-Object { $_.id -eq $lid.project }).Count })[0].id) } else { '' } }
            $idx = Read-DlJson $c.app 'lessen/index.json'
            $lesId = if ($idx) { @($idx.lessen | Where-Object { $gedaan -notcontains $_.id -and $_.actief -ne $false -and $mijn -contains (& $lesVak $_) -and (-not $mijnCel -or -not $_.cel -or $_.cel -eq 'alle' -or $_.cel -eq $mijnCel) }) | Select-Object -First 1 -ExpandProperty id }
            if ($lesId) { $les = Read-DlJson $c.app "lessen/$lesId.json" }
        }
        if (-not $les) { Log-Fout 'Geen les beschikbaar: wachtrij en lessenpool zijn op. De generator vult ze aan.'; exit }
    }
    $o = $les.opdracht

    # --- Reeks (eigen werkdagen; weekend en vrije dagen onderbreken niet) en aantal deze maand ---
    $reeks = Get-DlReeks $logs (Get-Date) $script:werkdagen
    $dezeMaand = @($logs | Where-Object { "$($_.datum)".StartsWith((Get-Date).ToString('yyyy-MM')) }).Count

    # --- UI ------------------------------------------------------------------
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Dagelijkse les" WindowStyle="None" AllowsTransparency="True"
        Background="#E60B1220" WindowState="Maximized" Topmost="True"
        ShowInTaskbar="True" FontFamily="Segoe UI" ResizeMode="NoResize">
  <Grid>
    <Border x:Name="Kaart" Background="#FFFFFF" CornerRadius="14" MaxWidth="780" Margin="24,32"
            VerticalAlignment="Center" Padding="38,30">
      <DockPanel>
        <StackPanel DockPanel.Dock="Top" Margin="0,0,0,16">
          <StackPanel Orientation="Horizontal">
            <Border Background="#EEF2FF" CornerRadius="10" Padding="10,3">
              <TextBlock x:Name="Badge" Foreground="#4338CA" FontSize="12" FontWeight="SemiBold"/>
            </Border>
            <TextBlock x:Name="Reeks" Foreground="#64748B" FontSize="12" Margin="12,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
          <TextBlock x:Name="Titel" FontSize="24" FontWeight="SemiBold" Foreground="#0F172A" TextWrapping="Wrap" Margin="0,12,0,0"/>
        </StackPanel>
        <Grid DockPanel.Dock="Bottom" Margin="0,20,0,0">
          <StackPanel x:Name="LinksKnoppen" Orientation="Horizontal" HorizontalAlignment="Left"/>
          <StackPanel x:Name="Knoppen" Orientation="Horizontal" HorizontalAlignment="Right"/>
        </Grid>
        <Border x:Name="Balk" DockPanel.Dock="Bottom" Background="#EEF2FF" CornerRadius="10" Padding="18,12,18,10"
                Margin="0,14,0,0" Visibility="Collapsed">
          <StackPanel x:Name="BalkInhoud"/>
        </Border>
        <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto">
          <StackPanel x:Name="Inhoud" Margin="0,0,10,0"/>
        </ScrollViewer>
      </DockPanel>
    </Border>
  </Grid>
</Window>
'@
    $win          = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $kaart        = $win.FindName('Kaart')
    $inhoud       = $win.FindName('Inhoud')
    $knoppen      = $win.FindName('Knoppen')
    $linksKnoppen = $win.FindName('LinksKnoppen')
    $scroll       = $win.FindName('Scroll')
    $balk         = $win.FindName('Balk')         # vaste balk boven de knoppen (reactie, feedback, hoe ging het)
    $balkInhoud   = $win.FindName('BalkInhoud')
    $scroll.MaxHeight = [Windows.SystemParameters]::PrimaryScreenHeight - 330

    $typeNaam = @{ basis = 'Basis'; verdieping = 'Verdieping'; herhaling = 'Herhaling'; nieuws = 'Nieuws' }[[string]$les.type]
    if (-not $typeNaam) { $typeNaam = $les.type }
    # Vroeg je de laatste 60 dagen om meer over een vaardigheid van deze les? Zelfde regel als gevraagd() in docs/app.js
    $grens60 = (Get-Date).AddDays(-60).ToString('yyyy-MM-dd'); $lesM = @($les.matrix | ForEach-Object { "$_" })
    $gevraagd = @($logs | Where-Object { $_.reactie -eq 'meer' -and $_.id -ne $les.id -and "$($_.datum)".Length -ge 10 -and "$($_.datum)".Substring(0, 10) -ge $grens60 -and @($_.matrix | Where-Object { $lesM -contains "$_" }).Count }).Count -gt 0
    $win.FindName('Badge').Text = ('{0}  ·  {1}{2}' -f $les.vakgebied, $typeNaam, $(if ($gevraagd) { '  ·  Je vroeg om meer hierover' } else { '' }))
    $win.FindName('Reeks').Text = ('Les {4} van 2 vandaag  ·  reeks: {0} {1}  ·  deze maand {2} {3}' -f $reeks, $(if ($reeks -eq 1) { 'dag' } else { 'dagen' }), $dezeMaand, $(if ($dezeMaand -eq 1) { 'les' } else { 'lessen' }), [Math]::Min(2, $script:aantal + 1))
    $win.FindName('Titel').Text = $les.titel

    function Kleur($hex) { (New-Object Windows.Media.BrushConverter).ConvertFromString($hex) }
    function Rand($l, $t, $r, $b) { New-Object Windows.Thickness($l, $t, $r, $b) }

    function Nieuw-Alinea([string]$tekst, [double]$grootte = 15, [string]$kleur = '#1E293B') {
        $tb = New-Object Windows.Controls.TextBlock
        $tb.TextWrapping = 'Wrap'; $tb.FontSize = $grootte; $tb.LineHeight = [math]::Round($grootte * 1.5)
        $tb.Margin = Rand 0 0 0 10; $tb.Foreground = Kleur $kleur
        $tekst = [regex]::Replace($tekst, '(?m)^- ', [string][char]0x2022 + '  ')
        foreach ($deel in [regex]::Split($tekst, '(\*\*[^*]+\*\*|\*[^*\s][^*]*\*)')) {
            if ($deel -eq '') { continue }
            $run = New-Object Windows.Documents.Run
            if ($deel -match '^\*\*(.+)\*\*$') { $run.Text = $Matches[1]; $run.FontWeight = [Windows.FontWeights]::SemiBold }
            elseif ($deel -match '^\*([^*]+)\*$') { $run.Text = $Matches[1]; $run.FontStyle = [Windows.FontStyles]::Italic }
            else { $run.Text = $deel }
            $tb.Inlines.Add($run)
        }
        $tb
    }
    function Toon-Tekst([string]$tekst, [double]$grootte = 15, [string]$kleur = '#1E293B') {
        if (-not $tekst) { return }
        foreach ($p in ($tekst -split "(?:\r?\n){2,}")) {
            if ($p.Trim()) { [void]$inhoud.Children.Add((Nieuw-Alinea $p.Trim() $grootte $kleur)) }
        }
    }
    function Toon-Label([string]$tekst) {
        $tb = New-Object Windows.Controls.TextBlock
        $tb.Text = $tekst.ToUpper(); $tb.FontSize = 11; $tb.FontWeight = [Windows.FontWeights]::Bold
        $tb.Foreground = Kleur '#6366F1'; $tb.Margin = Rand 0 14 0 6
        [void]$inhoud.Children.Add($tb)
    }
    function Toon-Kader([string]$tekst, [string]$achtergrond, [string]$rand, [string]$label = '') {
        $b = New-Object Windows.Controls.Border
        $b.Background = Kleur $achtergrond; $b.BorderBrush = Kleur $rand; $b.BorderThickness = Rand 3 0 0 0
        $b.CornerRadius = New-Object Windows.CornerRadius(6); $b.Padding = Rand 16 12 16 4; $b.Margin = Rand 0 6 0 12
        $sp = New-Object Windows.Controls.StackPanel
        if ($label) {
            $lb = New-Object Windows.Controls.TextBlock
            $lb.Text = $label.ToUpper(); $lb.FontSize = 11; $lb.FontWeight = [Windows.FontWeights]::Bold
            $lb.Foreground = Kleur '#475569'; $lb.Margin = Rand 0 0 0 6
            [void]$sp.Children.Add($lb)
        }
        foreach ($p in ($tekst -split "(?:\r?\n){2,}")) { if ($p.Trim()) { [void]$sp.Children.Add((Nieuw-Alinea $p.Trim() 15)) } }
        $b.Child = $sp
        [void]$inhoud.Children.Add($b)
    }
    function Nieuw-Knop([string]$tekst, [scriptblock]$actie, [switch]$Primair) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $tekst; $b.Padding = Rand 18 9 18 9; $b.Margin = Rand 8 0 0 0; $b.FontSize = 14
        $b.Cursor = [Windows.Input.Cursors]::Hand
        if ($Primair) { $b.Background = Kleur '#4F46E5'; $b.Foreground = Kleur '#FFFFFF'; $b.BorderBrush = Kleur '#4F46E5' }
        else { $b.Background = Kleur '#F1F5F9'; $b.Foreground = Kleur '#0F172A'; $b.BorderBrush = Kleur '#CBD5E1' }
        $b.Add_Click($actie)
        $b.Add_IsEnabledChanged({ $this.Opacity = $(if ($this.IsEnabled) { 1 } else { 0.4 }) })
        $b
    }
    function Leeg {
        $inhoud.Children.Clear(); $knoppen.Children.Clear(); $linksKnoppen.Children.Clear(); $scroll.ScrollToTop()
        $balkInhoud.Children.Clear(); $balk.Visibility = 'Collapsed'
    }
    function Voeg-UitstelKnop {
        if ($script:vrijblijvend) {
            $k = Nieuw-Knop 'Vandaag overslaan' { if (-not $Test) { Schrijf-Status 2 $uitstelSlot $uitstelTot }; $script:magSluiten = $true; $win.Close() }
            $k.Margin = Rand 0 0 8 0
            [void]$linksKnoppen.Children.Add($k)
            return
        }
        if (-not $script:uitstelGebruikt) {
            $k = Nieuw-Knop 'Later (2 uur)' { Stel-Uit }
            $k.Margin = Rand 0 0 8 0
            [void]$linksKnoppen.Children.Add($k)
        } elseif ($c) {
            # Al een keer uitgesteld: niet nog eens, wel de les zelf in de browser doen wanneer het uitkomt
            $k = Nieuw-Knop 'Beantwoord in de browser' { Stel-UitNaarBrowser }
            $k.Margin = Rand 0 0 8 0; $k.ToolTip = 'De pop-up komt dit dagdeel niet meer terug. Doe de les op de website wanneer het jou uitkomt.'
            [void]$linksKnoppen.Children.Add($k)
        }
    }
    function Stel-UitNaarBrowser {
        # Pop-up weg tot het einde van dit dagdeel (ochtend tot 12:30, middag tot het eind van de dag)
        $tot = if ($slot -eq 'ochtend') { (Get-Date).Date.AddHours(12).AddMinutes(30) } else { (Get-Date).Date.AddDays(1).AddSeconds(-1) }
        if (-not $Test) { Schrijf-Status $script:aantal $slot $tot.ToString('s') }
        $url = "https://$($c.cfg.eigenaar).github.io/$($c.cfg.appRepo)/#vandaag"
        if (Test-WebAdres $url) { Start-Process $url }
        $script:magSluiten = $true; $win.Close()
    }
    function Voeg-WegKnop {
        $k = Nieuw-Knop 'Venster even weg' { $win.WindowState = 'Minimized' }
        $k.Margin = Rand 0 0 8 0; $k.ToolTip = 'Minimaliseert de les zodat je kunt opzoeken of met Claude kunt werken. Terug via de taakbalk.'
        [void]$linksKnoppen.Children.Add($k)
    }

    function Stel-Uit {
        if (-not $Test) { Schrijf-Status $script:aantal $slot ((Get-Date).AddHours(2).ToString('s')) }
        $script:magSluiten = $true; $win.Close()
    }

    # --- Fasen ---------------------------------------------------------------
    $script:uitlegGetoond = $false
    $script:keuze = -1
    $script:resultaat = ''
    $script:reactie = ''      # optioneel: meer, makkelijk of niet-relevant (zelfde als REACTIES in docs/app.js)
    $script:antwoord = ''
    $script:minTekens = if ($o.minTekens) { [int]$o.minTekens } else { 40 }

    # Altijd eerst de opdracht (het oude veld volgorde = uitleg-eerst wordt genegeerd): de uitleg komt na het antwoord

    function Fase-Opdracht {
        Leeg
        if (-not $script:uitlegGetoond -and $les.intro) { Toon-Tekst $les.intro 15 '#334155' }
        $label = @{ meerkeuze = 'Vraag'; open = 'Denk na'; 'zoek-op' = 'Zoek het op'; 'maak-met-claude' = 'Maak het met Claude' }[[string]$o.soort]
        Toon-Label $label
        Toon-Tekst $o.vraag 16 '#0F172A'
        if ($o.hint) { Toon-Tekst ('Tip: ' + $o.hint) 13 '#64748B' }
        Voeg-UitstelKnop

        if ($o.soort -eq 'meerkeuze') {
            $script:controleerKnop = Nieuw-Knop 'Controleer' { Fase-Afronding } -Primair
            $script:controleerKnop.IsEnabled = $false
            $i = 0
            foreach ($optie in $o.opties) {
                $rb = New-Object Windows.Controls.RadioButton
                $rb.GroupName = 'opties'; $rb.Tag = $i; $rb.Margin = Rand 0 6 0 6; $rb.VerticalContentAlignment = 'Top'
                $tb = New-Object Windows.Controls.TextBlock
                $tb.Text = $optie; $tb.TextWrapping = 'Wrap'; $tb.FontSize = 15; $tb.Margin = Rand 6 -2 0 0
                $rb.Content = $tb
                $rb.Add_Checked({ $script:keuze = [int]$this.Tag; $script:controleerKnop.IsEnabled = $true })
                [void]$inhoud.Children.Add($rb)
                $i++
            }
            [void]$knoppen.Children.Add($script:controleerKnop)
        }
        else {
            if ($o.soort -ne 'open') { Voeg-WegKnop }
            $script:invoer = New-Object Windows.Controls.TextBox
            $script:invoer.AcceptsReturn = $true; $script:invoer.TextWrapping = 'Wrap'; $script:invoer.MinHeight = 150
            $script:invoer.FontSize = 14; $script:invoer.Padding = Rand 8 8 8 8; $script:invoer.Margin = Rand 0 8 0 4
            $script:invoer.VerticalScrollBarVisibility = 'Auto'; $script:invoer.MaxHeight = 320
            $script:teller = New-Object Windows.Controls.TextBlock
            $script:teller.FontSize = 12; $script:teller.Foreground = Kleur '#64748B'
            $script:teller.Text = "0 / $($script:minTekens) tekens minimaal"
            $script:indienKnop = Nieuw-Knop 'Indienen' { $script:antwoord = $script:invoer.Text.Trim(); Fase-Afronding } -Primair
            $script:indienKnop.IsEnabled = $false
            $script:invoer.Add_TextChanged({
                $n = $script:invoer.Text.Trim().Length
                $script:teller.Text = "$n / $($script:minTekens) tekens minimaal"
                $script:indienKnop.IsEnabled = ($n -ge $script:minTekens)
            })
            [void]$inhoud.Children.Add($script:invoer)
            [void]$inhoud.Children.Add($script:teller)
            [void]$knoppen.Children.Add($script:indienKnop)
            $null = $script:invoer.Focus()
        }
    }

    function Fase-Afronding {
        Leeg
        # Vaste opbouw na het antwoord, zelfde als lesAfronding() in docs/app.js: kern, afleiders en begrippen zijn
        # optioneel, zodat oudere lessen (met alleen een toelichting) er hetzelfde uitzien als voorheen
        $kern = if ($les.kern -is [string]) { $les.kern.Trim() } else { '' }
        $afleiders = if ($les.afleiders) { @($les.afleiders) } else { @() }
        if ($o.soort -eq 'meerkeuze') {
            $juist = [int]$o.juist
            $script:antwoord = [string]$o.opties[$script:keuze]
            if ($script:keuze -eq $juist) {
                $script:resultaat = 'goed'
                Toon-Kader ('**Goed!** ' + $(if ($kern) { $kern } else { $o.opties[$juist] })) '#F0FDF4' '#16A34A'
            } else {
                $script:resultaat = 'fout'
                # Met afleiders staat jouw keuze met de reden in 'Waarom de andere antwoorden niet kloppen'
                $tekst = '**Niet helemaal.** ' + $(if ($afleiders.Count) { '' } else { 'Jij koos: ' + $script:antwoord + "`n`n" }) + '**Juist is:** ' + $o.opties[$juist]
                if ($kern) { $tekst += "`n`n" + $kern }
                Toon-Kader $tekst '#FEF2F2' '#DC2626'
            }
        } else {
            Toon-Kader $script:antwoord '#F8FAFC' '#94A3B8' 'Jouw antwoord'
            if ($les.modelantwoord) { Toon-Kader $les.modelantwoord '#EEF2FF' '#6366F1' 'Zo zou een expert het doen' }
        }
        # "Zo werkt het" direct na het antwoord (veld kort, of '**Kort gezegd:**' aan het begin van de uitleg);
        # dan is de volledige uitleg uitklapbaar. Zelfde regel als kortEnRest() in docs/app.js.
        # Met een veld kort valt een 'Kort gezegd'-alinea weg uit de rest: nooit twee keer dezelfde tekst
        $kort = ''; $rest = [string]$les.uitleg
        if ($rest -match '^\s*\*\*Kort gezegd:?\*\*:?\s*([\s\S]*?)(?:\r?\n\s*\r?\n|$)([\s\S]*)$') { $kort = $Matches[1].Trim(); $rest = $Matches[2].Trim() }
        if ($les.kort -and "$($les.kort)".Trim()) { $kort = "$($les.kort)".Trim() }
        if ($kort) { Toon-Kader $kort '#F2FDE0' '#84CC16' 'Zo werkt het' }
        if ($les.toelichting) { Toon-Tekst $les.toelichting }
        # Per foute optie één zin, in de volgorde van de opties; koos je zelf een foute optie, dan staat die bovenaan
        if ($o.soort -eq 'meerkeuze' -and $afleiders.Count) {
            $volgorde = @(0..3 | Where-Object { $_ -ne $juist -and $afleiders[$_] -is [string] -and $afleiders[$_].Trim() } | Sort-Object { $_ -ne $script:keuze }, { $_ })
            if ($volgorde.Count) {
                Toon-Kader (($volgorde | ForEach-Object { '- ' + ($afleiders[$_].Trim() -replace '\s*\r?\n+\s*', ' ') + $(if ($_ -eq $script:keuze) { ' *(jouw keuze)*' } else { '' }) }) -join "`n") '#F8FAFC' '#94A3B8' 'Waarom de andere antwoorden niet kloppen'
            }
        }
        $begrippen = @($les.begrippen | Where-Object { $_.term -is [string] -and $_.term.Trim() -and $_.uitleg -is [string] -and $_.uitleg.Trim() } | Select-Object -First 4)
        if ($begrippen.Count) {
            Toon-Kader (($begrippen | ForEach-Object { '- **' + $_.term.Trim() + ':** ' + ($_.uitleg.Trim() -replace '\s*\r?\n+\s*', ' ') }) -join "`n") '#F8FAFC' '#CBD5E1' 'Begrippen'
        }
        if (-not $script:uitlegGetoond) {
            if ($kort) {
                if ($rest) {
                    $exp = New-Object Windows.Controls.Expander
                    $exp.Header = 'Lees de volledige uitleg'; $exp.FontSize = 14; $exp.Margin = Rand 0 4 0 10; $exp.Foreground = Kleur '#4338CA'
                    $paneel = New-Object Windows.Controls.StackPanel; $paneel.Margin = Rand 0 8 0 0
                    $hoofd = $inhoud; $inhoud = $paneel; Toon-Tekst $rest; $inhoud = $hoofd
                    $exp.Content = $paneel; [void]$inhoud.Children.Add($exp)
                }
            } else { Toon-Label 'Uitleg'; Toon-Tekst $rest }
            $script:uitlegGetoond = $true
        }
        if ($les.kernpunt) { Toon-Kader $les.kernpunt '#FFFBEB' '#D97706' 'Onthoud' }
        if ($les.toepassing) { Toon-Kader $les.toepassing '#F0F9FF' '#0284C7' 'Probeer vandaag' }
        if ($les.bron -and $les.bron.url -and (Test-WebAdres $les.bron.url)) {
            $tb = New-Object Windows.Controls.TextBlock
            $tb.FontSize = 13; $tb.Margin = Rand 0 4 0 4; $tb.TextWrapping = 'Wrap'
            $tb.Inlines.Add('Bron: ')
            $h = New-Object Windows.Documents.Hyperlink
            $h.Inlines.Add($(if ($les.bron.titel) { $les.bron.titel } else { $les.bron.url }))
            $h.NavigateUri = [uri]$les.bron.url
            $h.Add_Click({ if (Test-WebAdres $this.NavigateUri.AbsoluteUri) { Start-Process $this.NavigateUri.AbsoluteUri; $win.WindowState = 'Minimized' } })
            $tb.Inlines.Add($h)
            [void]$inhoud.Children.Add($tb)
        }
        # Kennisvideo: alleen een echte YouTube-video (zelfde regel als beheer/lescontrole.ps1)
        if ($les.video -and [string]$les.video.url -match '^https://www\.youtube\.com/watch\?v=[A-Za-z0-9_-]{11}$' -and (Test-WebAdres $les.video.url)) {
            $tb = New-Object Windows.Controls.TextBlock
            $tb.FontSize = 13; $tb.Margin = Rand 0 2 0 4; $tb.TextWrapping = 'Wrap'
            $tb.Inlines.Add('Wil je er meer over weten? Kijk deze video: ')
            $h = New-Object Windows.Documents.Hyperlink
            $h.Inlines.Add([string]$les.video.titel)
            $h.NavigateUri = [uri]$les.video.url
            $h.Add_Click({ if (Test-WebAdres $this.NavigateUri.AbsoluteUri) { Start-Process $this.NavigateUri.AbsoluteUri; $win.WindowState = 'Minimized' } })
            $tb.Inlines.Add($h)
            if ($les.video.kanaal) { $tb.Inlines.Add(" ($($les.video.kanaal))") }
            [void]$inhoud.Children.Add($tb)
        }

        $script:afrondKnop = Nieuw-Knop 'Afronden' { Sla-Op } -Primair
        $script:afrondDashKnop = Nieuw-Knop 'Afronden en voortgang bekijken' { $script:openDashboard = $true; Sla-Op }
        $script:afrondDashKnop.Margin = Rand 0 0 0 0
        [void]$knoppen.Children.Add($script:afrondDashKnop)
        # Alles wat je hier kunt kiezen staat in een vaste balk boven de knoppen, niet onderaan de uitleg:
        # zo zie je zonder scrollen dat het kan (zelfde opbouw als de reactie-kaart in docs/app.js)
        $balk.Visibility = 'Visible'
        if (-not $Snapshot) { $scroll.MaxHeight = [Math]::Max(200, [Windows.SystemParameters]::PrimaryScreenHeight - 330 - $(if ($o.soort -ne 'meerkeuze') { 190 } else { 130 })) }
        $hoofd = $inhoud; $inhoud = $balkInhoud
        if ($o.soort -ne 'meerkeuze') {
            # Zelfbeoordeling bepaalt of het onderwerp later terugkomt
            $script:afrondKnop.IsEnabled = $false
            $script:afrondDashKnop.IsEnabled = $false
            $tb = Nieuw-Alinea '**Hoe ging het?** Kies er één om af te ronden.' 14 '#0F172A'; $tb.Margin = Rand 0 0 0 6
            [void]$inhoud.Children.Add($tb)
            $rij = New-Object Windows.Controls.WrapPanel
            $rij.Margin = Rand 0 0 0 8
            foreach ($s in @(@('goed', 'Wist ik goed'), @('deels', 'Deels'), @('fout', 'Wist ik niet'))) {
                $k = Nieuw-Knop $s[1] {
                    $script:resultaat = [string]$this.Tag
                    foreach ($c in $script:scoreKnoppen) { $c.Background = Kleur '#F1F5F9'; $c.Foreground = Kleur '#0F172A' }
                    $this.Background = Kleur '#0F172A'; $this.Foreground = Kleur '#FFFFFF'
                    $script:afrondKnop.IsEnabled = $true
                    $script:afrondDashKnop.IsEnabled = $true
                }
                $k.Tag = $s[0]; $k.Margin = Rand 0 0 8 0
                [void]$rij.Children.Add($k)
            }
            $script:scoreKnoppen = @($rij.Children)
            [void]$inhoud.Children.Add($rij)
        }
        # Reactie met één tik (optioneel); nog een keer tikken haalt hem weer weg
        $tb = Nieuw-Alinea '**Wat vind je van deze les?** Eén tik is genoeg. Zo kiest de generator je volgende lessen beter.' 14 '#0F172A'; $tb.Margin = Rand 0 0 0 6
        [void]$inhoud.Children.Add($tb)
        $rij = New-Object Windows.Controls.WrapPanel
        foreach ($s in @(@('meer', 'Hier wil ik meer over'), @('makkelijk', 'Te makkelijk'), @('niet-relevant', 'Niet relevant voor mij'))) {
            $k = Nieuw-Knop $s[1] {
                $script:reactie = $(if ($script:reactie -eq [string]$this.Tag) { '' } else { [string]$this.Tag })
                foreach ($c in $script:reactieKnoppen) {
                    $aan = $script:reactie -eq [string]$c.Tag
                    $c.Background = Kleur $(if ($aan) { '#0F172A' } else { '#FFFFFF' }); $c.Foreground = Kleur $(if ($aan) { '#FFFFFF' } else { '#0F172A' })
                }
            }
            $k.Tag = $s[0]; $k.Margin = Rand 0 0 8 8; $k.Background = Kleur '#FFFFFF'
            [void]$rij.Children.Add($k)
        }
        $script:reactieKnoppen = @($rij.Children)
        [void]$inhoud.Children.Add($rij)
        # Feedback gaat via de website (versleuteld naar de beheerder); de pop-up opent die direct bij deze les
        # (zonder installatie, zoals bij -LesBestand: het adres uit instellingen.json naast app\)
        $cfg = if ($c -and $c.cfg) { $c.cfg } else { try { [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'instellingen.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $null } }
        if ($cfg.eigenaar -and $cfg.appRepo -and [string]$les.id -match '^[a-z0-9-]{1,100}$') {
            $tb = New-Object Windows.Controls.TextBlock
            $tb.FontSize = 13; $tb.Margin = Rand 0 2 0 0; $tb.TextWrapping = 'Wrap'; $tb.Foreground = Kleur '#334155'
            $tb.Inlines.Add('Klopt er iets niet, is de vraag onduidelijk of heb je een idee? ')
            $h = New-Object Windows.Documents.Hyperlink
            $h.Inlines.Add('Geef feedback over deze les'); $h.FontWeight = [Windows.FontWeights]::SemiBold
            $h.NavigateUri = [uri]("https://$($cfg.eigenaar).github.io/$($cfg.appRepo)/#feedback/$($les.id)")
            $h.Add_Click({ if (Test-WebAdres $this.NavigateUri.AbsoluteUri) { Start-Process $this.NavigateUri.AbsoluteUri; $win.WindowState = 'Minimized' } })
            $tb.Inlines.Add($h)
            [void]$inhoud.Children.Add($tb)
        }
        $inhoud = $hoofd
        [void]$knoppen.Children.Add($script:afrondKnop)
    }

    function Sla-Op {
        if (-not $Test) {
            $script:teBewaren = @{
                regel = [ordered]@{
                    datum = (Get-Date).ToString('s'); id = $les.id; resultaat = $script:resultaat; soort = $o.soort; niveau = $les.niveau
                    matrix = @($les.matrix | Where-Object { $_ }); vakgebied = $les.vakgebied; onderwerp = $les.onderwerp; titel = $les.titel; type = $les.type
                }
                antwoord = $(if ($o.soort -ne 'meerkeuze') { $script:antwoord } else { '' })
            }
            if ($script:reactie) { $script:teBewaren.regel.reactie = $script:reactie }
            Schrijf-Status ($script:aantal + 1) $uitstelSlot $uitstelTot
        }
        $script:magSluiten = $true; $win.Close()
    }

    # Versleuteld opslaan; lukt dat niet (offline), dan beschermd bewaren en bij de volgende start opnieuw proberen
    function Synchroniseer {
        if (-not $script:teBewaren) { return }
        try { Opslaan-Resultaat $c $script:teBewaren.regel $script:teBewaren.antwoord }
        catch {
            Log-Fout "Opslaan mislukt, wordt later opnieuw geprobeerd: $($_.Exception.Message)"
            Save-DlGeheim (Join-Path $WachtMap ((Get-Date).ToString('yyyyMMdd-HHmmss') + '.dpapi')) ([pscustomobject]$script:teBewaren)
            return
        }
        # Scorebord: alleen goed en reeks, ondertekend; lukt het niet, dan werkt de website het later bij
        try { Write-DlScorebord $c (@($logs) + @([pscustomobject]$script:teBewaren.regel)) (Get-DlScorebordZichtbaar $c $s) (Get-Date) '' $null $script:werkdagen }
        catch { Log-Fout "Scorebord bijwerken mislukt: $($_.Exception.Message)" }
    }

    # --- Snapshot-modus (controle zonder venster) ----------------------------
    if ($Snapshot) {
        if (-not (Test-Path $Snapshot)) { New-Item -ItemType Directory $Snapshot | Out-Null }
        $scroll.MaxHeight = [double]::PositiveInfinity
        $win.WindowState = 'Normal'; $win.Topmost = $false; $win.ShowActivated = $false
        $win.Left = -20000; $win.Top = 0; $win.Width = 856; $win.SizeToContent = 'Height'
        $win.Show()
        function Maak-Snapshot($naam) {
            $win.UpdateLayout()
            $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$kaart.ActualWidth, [int]$kaart.ActualHeight, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
            $bmp.Render($kaart)
            $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
            $fs = [IO.File]::Create((Join-Path $Snapshot "$naam.png")); $enc.Save($fs); $fs.Close()
        }
        $kaart.Margin = Rand 0 0 0 0
        Fase-Opdracht; Maak-Snapshot '2-opdracht'
        if ($o.soort -eq 'meerkeuze') { $script:keuze = ([int]$o.juist + 1) % @($o.opties).Count }
        else { $script:antwoord = 'Voorbeeldantwoord van de gebruiker om de lay-out te testen.' }
        Fase-Afronding; Maak-Snapshot '3-afronding'
        if ($Opslaan) { if (-not $script:resultaat) { $script:resultaat = 'deels' }; Sla-Op; Synchroniseer }
        $script:magSluiten = $true; $win.Close()
        exit
    }

    # --- Starten -------------------------------------------------------------
    $script:magSluiten = $false
    $win.Add_Closing({ if (-not $script:magSluiten -and -not $script:vrijblijvend) { $_.Cancel = $true } })
    if ($script:vrijblijvend) { $win.Topmost = $false; $win.Add_KeyDown({ if ($_.Key -eq 'Escape') { $script:magSluiten = $true; $win.Close() } }) }
    $win.Add_KeyDown({ if ($Test -and $_.Key -eq 'Escape') { $script:magSluiten = $true; $win.Close() } })
    if ($AutoSluit -gt 0) {
        $timer = New-Object Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromSeconds($AutoSluit)
        $timer.Add_Tick({ $script:magSluiten = $true; $win.Close() })
        $timer.Start()
    }

    Fase-Opdracht

    $app = New-Object Windows.Application
    $app.ShutdownMode = 'OnMainWindowClose'
    # Afmelden/afsluiten van Windows nooit blokkeren
    $app.Add_SessionEnding({ $script:magSluiten = $true })
    [void]$app.Run($win)
    Synchroniseer
    if ($script:openDashboard -and $c) { Start-Process "https://$($c.cfg.eigenaar).github.io/$($c.cfg.appRepo)/" }
}
catch {
    Log-Fout ("FOUT: " + $_.Exception.Message + " @ regel " + $_.InvocationInfo.ScriptLineNumber)
    exit 1
}
