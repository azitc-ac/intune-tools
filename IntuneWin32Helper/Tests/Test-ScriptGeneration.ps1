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
    ('typo {0}a{1} {2}b{3}' -f [char]0x201E, [char]0x201C, [char]0x2018, [char]0x2019), '#VER# token', ('polish {0}{1}' -f [char]0x0141, [char]0x015A), ''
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
    "@{ Toolkit = @{ LogPath = 'x' } }" | Set-Content -LiteralPath (Join-Path $folder 'Config\config.psd1') -Encoding UTF8
}
function explorer { }
function pause { }
function Resolve-PackageLogo { }
function Open-ScriptForEditing { }

function New-Record([hashtable]$Values) {
    $record = [ordered]@{}
    foreach ($column in Get-AppsCsvColumns) { $record[$column] = '' }
    $record.DisplayName = 'Sample'; $record.Version = '1.0'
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
        @{ Version = '1:0' }, @{ Version = '1.0.' }, @{ Version = '' }, @{ Version = 'LatestAvailable' }, @{ Version = 'LatestAvailable'; ProgramID = 'a"; calc' }, @{ Version = 'LatestAvailable'; ProgramID = 'a$(x)' },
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
