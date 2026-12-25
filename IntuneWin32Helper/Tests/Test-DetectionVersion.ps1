<#
    .SYNOPSIS
    Verhaltenstest: der Versionsvergleich der Erkennungsvorlage und ihr Ergebnis (Exit-Code) gegen echte Registry-Eintraege.

    .DESCRIPTION
      1. Test-VersionReached aus Templates\detection_template.ps1: Versionen, die [System.Version] nicht lesen kann, Zusaetze,
         verschieden lange Versionen.
      2. Das erzeugte Skript laeuft gegen Eintraege unter HKCU (eigener Testschluessel, Log im Temp-Ordner): jeder Treffer des
         Praefixes zaehlt, ein genau gleich lautender Name geht vor.
#>
$ErrorActionPreference = 'Stop'

$rootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'Get-ToolFunctionsAst.ps1')
$ast = Get-ToolFunctionsAst (Join-Path $rootDir 'Functions')
foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
$template = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $rootDir 'Templates\detection_template.ps1'), [ref]$null, [ref]$null)
foreach ($fn in $template.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    if ($fn.Name -in 'Get-VersionParts', 'Compare-NumberList', 'Test-VersionReached') { . ([scriptblock]::Create($fn.Extent.Text)) }
}

$problems = @()

# 1) installiert, gefordert, erreicht?
$cases = @(
    @('1.2.3.4', '1.2.3.4', $true), @('1.2.3.5', '1.2.3.4', $true), @('1.2.3.3', '1.2.3.4', $false), @('1.10', '1.9', $true),
    @('2025', '2025', $true), @('2025.1', '2025', $true), @('2024.9', '2025', $false), @('1.2', '1.2.0.0', $true), @('1.2.3.4.5', '1.2.3.4.4', $true),
    @('v1.0', '1.0', $true), @('1.0', 'v1.0', $true), @('1.2.3', '1.2.3-beta', $true), @('1.2.2', '1.2.3-beta', $false),
    @('9.99.9-9', '9.99.9-8', $true), @('9.99.9-7', '9.99.9-8', $false), @('19.0.0.0.0', '19c x64', $true), @('18.0', '19c x64', $false),
    @('8.00 Compilation 1 (Patch 11)', '8.00 Compilation 1 (Patch 11)', $true), @('8.00 Compilation 1 (Patch 5)', '8.00 Compilation 1 (Patch 11)', $false), @('8.00 Compilation 1 (Patch 12)', '8.00 Compilation 1 (Patch 11)', $true),
    @('', '1.0', $false), @('abc', '1.0', $false), @('abc', 'abc', $true), @('1.0', 'abc', $false), @('20250101123456789', '20250101123456788', $true)
)
foreach ($case in $cases) {
    $got = Test-VersionReached -Installed $case[0] -Target $case[1]
    if ($got -isnot [bool] -or $got -ne $case[2]) { $problems += "installed [$($case[0])], required [$($case[1])]: $got, expected $($case[2])" }
}

# 2) das ganze Skript
$id = 'iw32h-detect-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$work = Join-Path ([System.IO.Path]::GetTempPath()) $id
$key = "HKCU:\Software\$id"
$null = New-Item -ItemType Directory -Force -Path $work
function Remove-TestKey {
    if (-not (Test-Path -LiteralPath $key)) { return }
    Get-ChildItem -LiteralPath $key | Remove-Item -Force
    Remove-Item -LiteralPath $key -Force
}
try {
    function Set-Entries($Entries) {
        Remove-TestKey
        $null = New-Item -Path $key -Force
        $i = 0
        foreach ($entry in $Entries) {
            $sub = New-Item -Path (Join-Path $key ('e{0}' -f $i++))
            $null = New-ItemProperty -LiteralPath $sub.PSPath -Name DisplayName -Value $entry[0]
            if ($entry[2]) { Set-RawValue -Key (($key -replace '^HKCU:\\', '') + '\' + $sub.PSChildName) }
            if ($null -ne $entry[1]) { $null = New-ItemProperty -LiteralPath $sub.PSPath -Name DisplayVersion -Value $entry[1] }
        }
    }
    function Get-DetectionExit([string]$Name, [string]$Version) {
        Write-DetectionScript -AppFolder $work -AppName $Name -AppVersion $Version -RootDir $rootDir
        $file = Join-Path $work 'detection.ps1'
        $text = [IO.File]::ReadAllText($file)
        $changed = $text.Replace('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', $key).Replace('HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall', "$key-none").Replace('$env:ProgramData\Microsoft\IntuneManagementExtension\Logs', $work)
        if ($changed.Contains('HKLM:') -or $changed.Contains('$env:ProgramData')) { throw 'the test could not redirect the detection script' }
        [IO.File]::WriteAllText($file, $changed, (New-Object System.Text.UTF8Encoding $true))
        $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $file
        return $LASTEXITCODE
    }
    # Ein beschaedigter Eintrag, wie ihn aeltere NetBeans-Installer schreiben: ein DWORD mit 8 Byte. Get-ItemProperty wirft daran.
    Add-Type -Namespace Iw32h -Name Reg -MemberDefinition '[System.Runtime.InteropServices.DllImport("advapi32", CharSet=System.Runtime.InteropServices.CharSet.Unicode)] public static extern int RegSetKeyValueW(System.IntPtr k, string s, string n, int t, byte[] d, int l);'
    function Set-RawValue([string]$Key) { $rc = [Iw32h.Reg]::RegSetKeyValueW([IntPtr]::new(-2147483647), $Key, 'NoModify', 4, [byte[]](1, 0, 0, 0, 0, 0, 0, 0), 8); if ($rc) { throw "RegSetKeyValue $rc" } }
    $runs = @(
        @{ Entries = @(@('Broken', '1.0', $true), @('Sample Tool', '2.0')); Name = 'Sample Tool'; Version = '2.0'; Exit = 0 },
        @{ Entries = @(, @('Sample Tool', '2025')); Name = 'Sample Tool'; Version = '2025'; Exit = 0 },
        @{ Entries = @(, @('Sample Tool', '2024')); Name = 'Sample Tool'; Version = '2025'; Exit = 1 },
        @{ Entries = @(@('Sample Tool 1.0', '1.0'), @('Sample Tool 2.0', '2.0')); Name = 'Sample Tool'; Version = '2.0'; Exit = 0 },
        @{ Entries = @(@('Git', '2.1'), @('GitHub Desktop', '3.4')); Name = 'Git'; Version = '2.4'; Exit = 1 },
        @{ Entries = @(, @('Sample Tool', $null)); Name = 'Sample Tool'; Version = '1.0'; Exit = 1 },
        @{ Entries = @(, @('Other', '1.0')); Name = "O'Brien `$(exit 7)"; Version = '1.0'; Exit = 1 }
    )
    foreach ($run in $runs) {
        Set-Entries $run.Entries
        $exit = Get-DetectionExit $run.Name $run.Version
        if ($exit -ne $run.Exit) { $problems += "$($run.Name) $($run.Version) against $(($run.Entries | ForEach-Object { $_ -join ' ' }) -join ' + '): exit $exit, expected $($run.Exit)" }
    }
}
finally {
    Remove-TestKey
    $null = Remove-PackageFolder -Path $work -PacketRoot ([System.IO.Path]::GetTempPath()) 6>$null
}

if ($problems.Count -gt 0) {
    foreach ($p in $problems) { [Console]::WriteLine("FAIL: $p") }
    exit 1
}
[Console]::WriteLine('Detection: versions beyond System.Version compare correctly, every matching entry counts, an exact name wins. PASS')
exit 0
