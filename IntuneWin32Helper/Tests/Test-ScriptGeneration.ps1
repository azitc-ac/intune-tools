<#
    .SYNOPSIS
    Verhaltenstest: Werte aus Apps.csv landen als Text in den erzeugten Skripten, nie als Code - und was nicht baubar ist, wird
    vor dem Bau abgewiesen.

    .DESCRIPTION
    Geprueft wird:

      1. ConvertTo-PsDqLiteral / Expand-TemplateText: jeder Wert kommt nach dem Einlesen des erzeugten Strings unveraendert heraus.
      2. Build-AppPackage (Vorlage und explorer/pause gestellt): Name und Hersteller mit ' $ $(...) und typografischen Zeichen
         ergeben drei Skripte ohne Syntaxfehler, ohne ausfuehrbaren Ausdruck und mit genau diesen Werten; UTF-8 mit BOM.
      3. Get-AppRecordProblem: unzulaessige Zeichen, Version, ProgramID, Architecture, MinimumOS, kaputte Befehle.
      4. Build-AppPackage weist so eine Definition ab, BEVOR das vorhandene Paket entfernt wird; zu lange Pfade ebenso.
      5. Die mitgelieferte Apps.csv enthaelt keine Zeile, die der Bau abweist.
      6. deploy.ps1 (= "Ready") entsteht erst am Ende; leere und fehlerhafte Pakete gibt es nicht; Files\ ueberlebt einen Neubau;
         der Inhalts-Stempel aendert sich mit dem Inhalt.
      7. ProductCode, Version und Dateinamen der Definition gegen Files\.
      8. Apps.csv in den Formaten, die Excel schreibt; keine Aenderung eines anderen geht verloren.
#>
$ErrorActionPreference = 'Stop'

$rootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'Get-ToolFunctionsAst.ps1')
$ast = Get-ToolFunctionsAst (Join-Path $rootDir 'Functions')
foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}

$problems = @()
function Test-That([bool]$condition, [string]$what) { if (-not $condition) { $script:problems += $what } }

$nasty = @(
    "O'Brien & Sons; Ltd", 'Cost $5 Inc $& $1', 'Tool $(Write-Output INJECTED) $env:TEMP', 'back`tick', 'say "hi"',
    ('typo {0}a{1} {2}b{3}' -f [char]0x201E, [char]0x201C, [char]0x2018, [char]0x2019), '#VER# token', ('polish {0}{1}' -f [char]0x0141, [char]0x015A)
)

# 1) Hin und zurueck
foreach ($value in $nasty) {
    $line = Expand-TemplateText -Lines @('$x = "#DN#"') -Values @{ '#DN#' = $value; '#VER#' = 'WRONG' }
    $tokens = $null; $errors = $null
    $tree = [System.Management.Automation.Language.Parser]::ParseInput($line, [ref]$tokens, [ref]$errors)
    Test-That (@($errors).Count -eq 0) "template value [$value] gives a syntax error: $line"
    Test-That (@($tree.FindAll({ param($n) $n -is [System.Management.Automation.Language.SubExpressionAst] -or ($n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -ne 'x') }, $true)).Count -eq 0) "template value [$value] is code: $line"
    if (@($errors).Count -eq 0) { . ([scriptblock]::Create($line)); Test-That ($x -ceq $value) "template value [$value] came back as [$x]" }
}
Test-That ((Expand-TemplateText -Lines @('# #XYZ# "#DN#"') -Values @{ '#DN#' = 'a' }) -ceq '# #XYZ# "a"') 'an unknown token was touched'

# --- Bau ohne PSADT-Modul, Explorer und Rueckfrage
function New-ADTTemplate {
    param($Destination, $Name)
    $folder = Join-Path $Destination $Name
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $folder 'Config'), (Join-Path $folder 'Files')
    @('$adtSession = @{', "    AppVendor = ''", "    AppName = ''", "    AppVersion = ''", "    AppScriptDate = '2000-12-31'", "    AppScriptAuthor = '<author name>'", '}',
      '    ## <Perform Installation tasks here>', '    ## <Perform Uninstallation tasks here>') | Set-Content -LiteralPath (Join-Path $folder 'Invoke-AppDeployToolkit.ps1') -Encoding UTF8
    'placeholder' | Set-Content -LiteralPath (Join-Path $folder 'Files\Add Setup Files Here.txt')   # liegt so in der echten Vorlage
    "@{ Toolkit = @{ LogPath = 'x' } }" | Set-Content -LiteralPath (Join-Path $folder 'Config\config.psd1') -Encoding UTF8
}
function explorer { }
function pause { }
function Resolve-PackageLogo { }
function Open-ScriptForEditing { }

function New-Record([hashtable]$Values) {
    $record = [ordered]@{}
    foreach ($column in Get-AppsCsvColumns) { $record[$column] = '' }
    $record.DisplayName = 'Sample'; $record.Version = '1.0'; $record.Publisher = 'Contoso'
    foreach ($key in $Values.Keys) { $record[$key] = $Values[$key] }
    [pscustomobject]$record
}
function Get-Assigned([string]$Path, [string]$Name) {
    # Wert einer Zuweisung (oder eines Hashtable-Eintrags), ohne das Skript auszufuehren
    $tree = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    foreach ($s in $tree.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        if ($s.Left.Extent.Text -eq "`$$Name") { return $s.Right.Expression.SafeGetValue() }
    }
    foreach ($h in $tree.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
        foreach ($pair in $h.KeyValuePairs) { if ($pair.Item1.Extent.Text -eq $Name) { return $pair.Item2.PipelineElements[0].Expression.SafeGetValue() } }
    }
}

$work = Join-Path ([System.IO.Path]::GetTempPath()) ('iw32h-gen-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Force -Path $work
try {
    # 2) Namen mit allem, was ein Ordnername hergibt; Hersteller mit allem
    foreach ($name in "O'Brien", 'Tool $(Write-Output INJECTED) 100%', ('Mac{0}s {1}' -f [char]0x2019, [char]0x0141), 'a$1b $& (x64) {x}') {
        foreach ($publisher in $nasty) {
            $record = New-Record @{ DisplayName = $name; Publisher = $publisher; InstallCmd = ("Write-Output '{0}'" -f [char]0x0141) }
            $folder = $null
            try { $folder = @(Build-AppPackage -App $record -PacketRoot $work -RootDir $rootDir -ToolVersion '1' 6>$null 3>$null) | Select-Object -Last 1 }
            catch { $problems += "build [$name] [$publisher]: $($_.Exception.Message)"; continue }
            $psadt = Join-Path $folder 'in\Invoke-AppDeployToolkit.ps1'
            foreach ($file in $psadt, (Join-Path $folder 'deploy.ps1'), (Join-Path $folder 'detection.ps1')) {
                try { Assert-ScriptParses -Path $file } catch { $problems += "[$name] [$publisher]: $($_.Exception.Message)" }
            }
            Test-That ((Get-Assigned $psadt 'AppName') -ceq $name) "[$name] PSADT AppName is [$(Get-Assigned $psadt 'AppName')]"
            Test-That ((Get-Assigned $psadt 'AppVendor') -ceq $publisher) "[$publisher] PSADT AppVendor is [$(Get-Assigned $psadt 'AppVendor')]"
            foreach ($pair in @('deploy.ps1', 'Displayname', $name), @('deploy.ps1', 'Publisher', $publisher), @('detection.ps1', 'PackageID', $name), @('detection.ps1', 'ArpName', $name)) {
                $got = $null; try { $got = Get-Assigned (Join-Path $folder $pair[0]) $pair[1] } catch { $got = 'CODE' }
                Test-That ($got -ceq $pair[2]) "$($pair[0]) `$$($pair[1]) is [$got], expected [$($pair[2])]"
            }
            $bytes = [IO.File]::ReadAllBytes($psadt)
            Test-That ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) 'Invoke-AppDeployToolkit.ps1 lost its BOM when the commands were inserted'
            Test-That ([IO.File]::ReadAllText($psadt).Contains([string][char]0x0141)) 'a character outside the ANSI code page was replaced in Invoke-AppDeployToolkit.ps1'
        }
    }

    # 3) Regeln
    $reject = @(
        @{ DisplayName = 'Foo: Bar' }, @{ DisplayName = 'What?' }, @{ DisplayName = 'Tool "Pro"' }, @{ DisplayName = 'A/B' }, @{ DisplayName = 'A\B' }, @{ DisplayName = 'A [x64]' }, @{ DisplayName = 'a`b' }, @{ DisplayName = "a`nb" }, @{ DisplayName = ' ' },
        @{ Version = '1:0' }, @{ Publisher = ' ' }, @{ DisplayName = 'Foo ' }, @{ Version = ' 1.0' }, @{ ArpName = '*' }, @{ ArpName = 'A [x64]' }, @{ MsiProductCode = 'no-guid' }, @{ MsiProductCode = '{23170F69-40C1-2702-2409-000001000000}'; Version = '5.4 x64' }, @{ Version = '1.0.' }, @{ Version = '' }, @{ Version = 'LatestAvailable' }, @{ Version = 'LatestAvailable'; ProgramID = 'a"; calc' }, @{ Version = 'LatestAvailable'; ProgramID = 'a$(x)' },
        @{ Architecture = 'arm' }, @{ MinimumOS = 'W95' }, @{ InstallCmd = 'Do-It -Path "C:\x";"' + "`n" + 'Do-It "C:\Program Files\y"' }, @{ UninstallCmd = 'if (' }
    )
    foreach ($values in $reject) { Test-That ([bool](Test-AppRecord -Record (New-Record $values) -Others @())) "accepted: $(($values.GetEnumerator() | ForEach-Object { "$($_.Key)=[$($_.Value)]" }) -join ' ')" }
    foreach ($values in @{}, @{ Version = '19c x64' }, @{ Architecture = 'arm64'; MinimumOS = 'W10_22H2' }, @{ Version = 'LatestAvailable'; ProgramID = 'Notepad++.Notepad++' }, @{ InstallCmd = "Start-ADTProcess -FilePath 'x.exe'   # note" }) {
        $why = Test-AppRecord -Record (New-Record $values) -Others @()
        Test-That (-not $why) "refused: $why"
    }

    # 4) abgewiesen, ohne das alte Paket anzufassen
    $old = Join-Path $work 'Keep - 1.0'; $null = New-Item -ItemType Directory -Force -Path $old; 'x' | Set-Content (Join-Path $old 'mine.txt')
    foreach ($values in @{ DisplayName = 'Keep'; Architecture = 'arm' }, @{ DisplayName = 'Keep'; InstallCmd = 'if (' }, @{ DisplayName = 'Keep'; DetectionScript = 'd.ps1'; MsiProductCode = '{23170F69-40C1-2702-2409-000001000000}' }) {
        $message = ''
        try { $null = Build-AppPackage -App (New-Record $values) -PacketRoot $work -RootDir $rootDir -ToolVersion '1' 6>$null } catch { $message = $_.Exception.Message }
        Test-That ([bool]$message) 'the build accepted a definition the editor refuses'
    }
    Test-That (Test-Path -LiteralPath (Join-Path $old 'mine.txt')) 'the existing package was removed although the definition cannot be built'

    $module = Join-Path $work 'module'; $null = New-Item -ItemType Directory -Force -Path (Join-Path $module 'sub'); 'x' | Set-Content (Join-Path $module 'sub\file.txt')   # 13 Zeichen: \sub\file.txt
    $base = 'C:\' + ('p' * 200)                                                                        # 203 + 22 (\in\PSAppDeployToolkit) + 13 = 238
    Test-That (-not (Test-PackagePathLength -PackageFolder $base -ModuleBase $module -Limit 238)) 'a path at the limit was refused'
    Test-That ([bool]((Test-PackagePathLength -PackageFolder $base -ModuleBase $module -Limit 237) -match 'by 1 characters')) 'a path one over the limit was accepted, or the message does not say by how much'

    # 6) Ein Paket ist erst fertig, wenn der Bau durch ist; Files\ ueberlebt den Neubau; ein leeres Paket wird abgelehnt
    $script:typed = ''; $script:pauses = 0; $script:copyIn = @()
    function pause { $script:pauses++; foreach ($n in $script:copyIn) { 'data' | Set-Content -LiteralPath (Join-Path $script:folder6 "in\Files\$n") } }
    function Open-ScriptForEditing { param($Path) if ($script:typed) { Add-Content -LiteralPath $Path -Value $script:typed -Encoding UTF8 } }
    function Invoke-Build6([hashtable]$Values) {
        $script:folder6 = Join-Path $work ('{0} - 1.0' -f $Values.DisplayName)
        $message = ''
        try { $null = Build-AppPackage -App (New-Record $Values) -PacketRoot $work -RootDir $rootDir -ToolVersion '1' 6>$null } catch { $message = $_.Exception.Message }
        [pscustomobject]@{ Message = $message; Ready = (Test-Path -LiteralPath (Join-Path $script:folder6 'deploy.ps1')) }
    }
    $r = Invoke-Build6 @{ DisplayName = 'Empty' }
    Test-That ($r.Message -match 'install nothing' -and -not $r.Ready) "an empty package: '$($r.Message)', ready $($r.Ready)"
    $script:typed = 'if ('; $script:pauses = 0
    $r = Invoke-Build6 @{ DisplayName = 'Typo' }
    Test-That ($r.Message -match 'syntax error' -and -not $r.Ready -and $script:pauses -eq 4) "a syntax error typed by hand: '$($r.Message)', ready $($r.Ready), pauses $($script:pauses)"
    $script:typed = ''; $script:copyIn = @('setup-1.exe')
    $r = Invoke-Build6 @{ DisplayName = 'Kept'; InstallCmd = "Start-ADTProcess -FilePath 'setup-1.exe'" }
    Test-That (-not $r.Message -and $r.Ready) "a normal build: $($r.Message)"
    $print1 = Get-PackageContentFingerprint -PackageFolder $script:folder6
    $script:copyIn = @()
    $r = Invoke-Build6 @{ DisplayName = 'Kept'; InstallCmd = "Start-ADTProcess -FilePath 'setup-1.exe'" }
    Test-That ($r.Ready -and (Test-Path -LiteralPath (Join-Path $script:folder6 'in\Files\setup-1.exe'))) "the installer in Files\ was lost on a rebuild ($($r.Message))"
    Test-That (@(Get-ChildItem -LiteralPath $work -Filter '.files-*' -Force).Count -eq 0) 'a temporary Files folder was left behind'
    Test-That ((Get-PackageContentFingerprint -PackageFolder $script:folder6) -eq $print1) 'the same content has another fingerprint after a rebuild'
    Add-Content -LiteralPath (Join-Path $script:folder6 'in\Files\setup-1.exe') -Value 'more'
    Test-That ((Get-PackageContentFingerprint -PackageFolder $script:folder6) -ne $print1) 'a changed file in Files\ does not change the fingerprint'
    $notes = Format-IntuneAppNotes -ToolVersion '1' -DefinitionFingerprint 'aaaaaaaaaaaa' -ContentFingerprint $print1
    $app = [pscustomobject]@{ notes = $notes }
    Test-That ((Get-IntuneAppDefinitionFingerprint -App $app) -eq 'aaaaaaaaaaaa' -and (Get-IntuneAppContentFingerprint -App $app) -eq $print1) "the note is not read back: $notes"

    # 7) Inhalt gegen Definition
    $check = Get-PackageContentProblem -ContentPath (Join-Path $script:folder6 'in') -InstallCmd "Start-ADTProcess -FilePath 'setup-2.exe'; Start-ADTProcess -FilePath 'icacls.exe'"
    Test-That ($check.Warnings.Count -eq 1 -and $check.Warnings[0] -match 'setup-2.exe') "file name check: $($check.Warnings -join ' | ')"
    function Get-MsiProperties { param($Path) @{ ProductCode = '{11111111-1111-1111-1111-111111111111}'; ProductVersion = '5.4.3' } }
    'x' | Set-Content -LiteralPath (Join-Path $script:folder6 'in\Files\a.msi')
    $in6 = Join-Path $script:folder6 'in'
    Test-That ((Get-PackageContentProblem -ContentPath $in6 -MsiProductCode '{99999999-9999-9999-9999-999999999999}' -Version '6.0').Error -match 'never detect') 'another ProductCode was accepted'
    Test-That ((Get-PackageContentProblem -ContentPath $in6 -MsiProductCode '{11111111-1111-1111-1111-111111111111}' -Version '6.0').Error -match 'installs 5.4.3') 'an MSI older than the definition was accepted'
    Test-That (-not (Get-PackageContentProblem -ContentPath $in6 -MsiProductCode '{11111111-1111-1111-1111-111111111111}' -Version '5.4.3').Error) 'a matching MSI was refused'

    # 8) Apps.csv, wie Excel sie hinterlaesst; Aenderung durch jemand anders
    $csv = Join-Path $work 'csv'; $null = New-Item -ItemType Directory -Path $csv; $file = Join-Path $csv 'Apps.csv'
    $umlaut = 'Pr' + [char]0xFC + 'f'
    foreach ($case in @('ANSI', ';'), @('ANSI', ','), @('UTF8', ','), @('Unicode', "`t"), @('UTF8', ';')) {
        $text = ('DisplayName', 'Version', 'Publisher' -join $case[1]) + "`r`n" + ($umlaut, '1.0', 'x' -join $case[1]) + "`r`n" + ($case[1] * 2) + "`r`n"
        $enc = switch ($case[0]) { 'ANSI' { [Text.Encoding]::Default } 'UTF8' { New-Object Text.UTF8Encoding $true } 'Unicode' { [Text.Encoding]::Unicode } }
        [IO.File]::WriteAllText($file, $text, $enc)
        $rows = @(Read-AppsCsv -RootDir $csv 6>$null)
        Test-That ($rows.Count -eq 1 -and $rows[0].DisplayName -ceq $umlaut -and $rows[0].Version -eq '1.0') "Apps.csv $($case[0]) '$($case[1])': $($rows.Count) rows, $(@($rows)[0].DisplayName)"
    }
    Save-AppsCsv -RootDir $csv -Rows $rows
    $rows = @(Read-AppsCsv -RootDir $csv)
    Test-That ($rows[0].DisplayName -ceq $umlaut -and (Test-Path "$file.bak")) 'saving lost the umlaut or made no backup'
    Add-Content -LiteralPath $file -Value '"";"x";"Colleague";"2.0"' -Encoding UTF8
    $message = ''; try { Save-AppsCsv -RootDir $csv -Rows @() } catch { $message = $_.Exception.Message }
    Test-That ($message -match 'changed by someone else' -and [IO.File]::ReadAllText($file).Contains('Colleague')) "the row of a colleague was overwritten: $message"
    [IO.File]::WriteAllText($file, "a;b`r`n1;2"); $message = ''; try { $null = Read-AppsCsv -RootDir $csv } catch { $message = $_.Exception.Message }
    Test-That ($message -match 'no columns DisplayName') 'a file without the columns was read as empty'

    # 5) die mitgelieferte Liste
    foreach ($row in @(Read-AppsCsv -RootDir $rootDir)) {
        $why = Get-AppRecordProblem -Record $row
        Test-That (-not $why) "Apps.csv, $($row.DisplayName): $why"
    }
}
finally { $null = Remove-PackageFolder -Path $work -PacketRoot ([System.IO.Path]::GetTempPath()) 6>$null }

if ($problems.Count -gt 0) {
    foreach ($p in ($problems | Select-Object -Unique)) { [Console]::WriteLine("FAIL: $p") }
    exit 1
}
[Console]::WriteLine('Script generation: values stay text in all generated scripts, unbuildable definitions are refused before anything is deleted. PASS')
exit 0
