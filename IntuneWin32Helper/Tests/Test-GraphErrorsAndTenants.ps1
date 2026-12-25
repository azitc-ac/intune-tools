<#
    .SYNOPSIS
    Verhaltenstest: Graph-Fehler sagen Code, Text, request-id und Retry-After; Drosselung wird wiederholt; Geheimnisse und
    Beispielwerte des Tenant-Eintrags.

    .DESCRIPTION
      1. Invoke-ToolGraphRequest und Format-ErrorDetail gegen einen lokalen Server (127.0.0.1): echte WebException von Windows PowerShell 5.1.
      2. Jeder direkte Graph-Aufruf des Tools laeuft ueber Invoke-ToolGraphRequest (Ausnahme: die Probe in Test-TenantConfiguration).
      3. Get-DisplayableProperties und New-TenantGridItem: kein Klartext-Geheimnis in einer angezeigten Spalte.
      4. Beispielwerte aus config.sample.json fuehren zu keiner Anmeldung.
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
$script:slept = @()
function Start-Sleep { param($Seconds, $Milliseconds) $script:slept += $Seconds }

# 1) Server: beantwortet Anfragen der Reihe nach aus einer Liste
$listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$url = 'http://127.0.0.1:{0}/x' -f $listener.LocalEndpoint.Port
$answers = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
$methods = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
$worker = [powershell]::Create().AddScript({
    param($listener, $answers, $methods)
    while ($true) {
        try { $client = $listener.AcceptTcpClient() } catch { return }
        try {
            $stream = $client.GetStream(); $stream.ReadTimeout = 5000
            $buffer = New-Object byte[] 8192
            $text = ''
            do { $n = $stream.Read($buffer, 0, $buffer.Length); $text += [Text.Encoding]::ASCII.GetString($buffer, 0, $n) } while ($n -gt 0 -and $text -notmatch "`r`n`r`n")
            $null = $methods.Add($text.Split(' ')[0])
            $a = $answers.Dequeue()
            $body = [Text.Encoding]::UTF8.GetBytes($a.Body)
            $head = "HTTP/1.1 $($a.Status) X`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n$($a.Headers)`r`n"
            $bytes = [Text.Encoding]::ASCII.GetBytes($head) + $body
            $stream.Write($bytes, 0, $bytes.Length); $stream.Flush()
        }
        catch { } finally { $client.Close() }
    }
}).AddArgument($listener).AddArgument($answers).AddArgument($methods)
$null = $worker.BeginInvoke()

function Invoke-Case($Replies, [string]$Method = 'Get') {
    $answers.Clear(); $methods.Clear(); $script:slept = @()
    foreach ($r in $Replies) { $answers.Enqueue($r) }
    $result = [pscustomobject]@{ Value = $null; Detail = '' }
    $more = @{}; if ($Method -eq 'Patch') { $more.Body = [Text.Encoding]::UTF8.GetBytes('{}') }
    try { $result.Value = Invoke-ToolGraphRequest -Method $Method -Uri $url -Headers @{ Authorization = 'Bearer SECRETTOKEN' } @more 6>$null }
    catch { $result.Detail = Format-ErrorDetail $_ }
    return $result
}
$ok = @{ Status = 200; Headers = ''; Body = '{"value":[1]}' }
$throttled = @{ Status = 429; Headers = "Retry-After: 7`r`n"; Body = '{"error":{"code":"TooManyRequests","message":"slow down"}}' }
try {
    $r = Invoke-Case @(@{ Status = 403; Headers = "request-id: abc-123`r`n"; Body = '{"error":{"code":"Forbidden","message":"Application must have one of the following scopes: Grün"}}' })
    foreach ($part in 'Forbidden', 'following scopes: Grün', 'abc-123', 'Check tenant') { Test-That ($r.Detail.Contains($part)) "403: '$part' is missing in '$($r.Detail)'" }
    Test-That ($methods.Count -eq 1) "403 was repeated ($($methods.Count) calls)"
    Test-That (-not $r.Detail.Contains('SECRETTOKEN')) 'the message contains the token'

    $r = Invoke-Case @(@{ Status = 400; Headers = ''; Body = '{"error":{"code":"BadRequest","message":"{\"_version\":3,\"Message\":\"inner reason\"}"}}' })
    Test-That ($r.Detail.Contains('BadRequest: inner reason')) "400 with a nested Intune message: '$($r.Detail)'"

    $r = Invoke-Case @($throttled, $throttled, $ok)
    Test-That ($r.Value.value[0] -eq 1 -and $methods.Count -eq 3) "429, 429, 200: $($methods.Count) calls, '$($r.Detail)'"
    Test-That (($script:slept -join ',') -eq '7,7') "Retry-After 7 not used: waited $($script:slept -join ',')"
    $r = Invoke-Case @($throttled, $throttled, $throttled, $ok)
    Test-That ($methods.Count -eq 3 -and $r.Detail.Contains('slow down') -and $r.Detail.Contains('retry after 7 s')) "429 for good: $($methods.Count) calls, '$($r.Detail)'"
    $r = Invoke-Case @(@{ Status = 503; Headers = "Retry-After: 9999`r`n"; Body = '' }, $ok) 'Patch'
    Test-That ($methods.Count -eq 2 -and ($script:slept -join ',') -eq '30') "PATCH, 503 with a long Retry-After: $($methods.Count) calls, waited $($script:slept -join ',')"
    $r = Invoke-Case @(@{ Status = 500; Headers = ''; Body = '<html>' }, $ok)
    Test-That ($methods.Count -eq 1 -and $r.Detail) "500 was repeated or has no message"
}
finally { $listener.Stop(); $worker.Dispose() }

# 2) kein Aufruf daneben
foreach ($call in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-RestMethod' }, $true)) {
    $owner = $call.Parent
    while ($owner -and $owner -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $owner = $owner.Parent }
    Test-That ($owner -and $owner.Name -in 'Invoke-ToolGraphRequest', 'Test-TenantConfiguration') "Invoke-RestMethod outside Invoke-ToolGraphRequest: $($call.Extent.Text)"
}

# 3) Geheimnisse
$shown = @(Get-DisplayableProperties -Item ([pscustomobject]@{ appid = '1'; name = 'n'; clientSecret = 's' }))
Test-That (($shown -join ',') -eq 'appid,name') "select dialog shows: $($shown -join ',')"
$item = New-TenantGridItem -Name 'n' -AppId '1' -ClientSecret 'topsecret'
Test-That ($item.clientSecret -eq 'topsecret' -and $item.secretState -eq '(set)' -and (New-TenantGridItem -Name 'n' -AppId '1' -ClientSecret '').secretState -eq '(empty)') 'the tenant row loses the secret or shows it'
$settings = [IO.File]::ReadAllText((Join-Path $rootDir 'Functions\settingsdialogs.ps1'))
Test-That ($settings -notmatch 'Binding\("clientSecret"\)') 'the settings window binds a column to clientSecret'

# 4) Beispielwerte
function Test-IntuneAccessToken { $false }
$script:connect = { $global:AuthenticationHeader = @{ Authorization = "Bearer $ClientId" } }
function Connect-MSIntuneGraph { [CmdletBinding()] param($TenantID, $ClientId, $ClientSecret) $script:signIns++; $script:signedInTo = $TenantID; . $script:connect }
$script:signIns = 0
$sample = [IO.File]::ReadAllText((Join-Path $rootDir 'Config\config.sample.json')) | ConvertFrom-Json
foreach ($tenant in $sample.tenants) {
    $message = ''
    try { $null = Initialize-IntuneConnection -Tenant $tenant -Tenants $sample.tenants 6>$null } catch { $message = $_.Exception.Message }
    Test-That ($message -match 'sample values \(name, appid, clientSecret\)') "sample tenant '$($tenant.name)': '$message'"
}
Test-That ($script:signIns -eq 0) 'a sign-in was attempted with sample values'
$a = [pscustomobject]@{ name = 'contoso.onmicrosoft.com'; appid = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'; clientSecret = 'secret-a' }
$b = [pscustomobject]@{ name = 'fabrikam.onmicrosoft.com'; appid = '3f2504e0-4f89-11d3-9a0c-0305e82c3302'; clientSecret = 'secret-b' }
$global:IntuneWin32HelperTokenEntry = $null; $global:AuthenticationHeader = $null
$null = Initialize-IntuneConnection -Tenant $a -Tenants @($a, $b) 6>$null 4>$null
Test-That ($script:signIns -eq 1) 'a filled-in tenant is not signed in'

# 5) Nie mit dem Token eines anderen Tenants weiterarbeiten
function Test-IntuneAccessToken { [bool]$global:AuthenticationHeader }
$null = Initialize-IntuneConnection -Tenant $a -Tenants @($a, $b) 6>$null 4>$null
Test-That ($script:signIns -eq 1) 'a token that is still valid for the same entry is not reused'
$null = Initialize-IntuneConnection -Tenant $b -Tenants @($a, $b) 6>$null 4>$null
Test-That ($script:signedInTo -eq $b.name) 'another tenant without -Force keeps the token of the previous one'
$a.clientSecret = 'secret-new'
$script:connect = { Write-Error 'AADSTS7000222: the provided client secret keys for app are expired. secret-new'; Write-Warning 'no token' }
$message = ''
try { $null = Initialize-IntuneConnection -Tenant $a -Tenants @($a, $b) -Force 6>$null 4>$null } catch { $message = $_.Exception.Message }
Test-That ($message -match 'AADSTS7000222' -and $message -notmatch 'secret-new') "a failed sign-in: '$message'"
Test-That (-not $global:AuthenticationHeader) 'after a failed sign-in the token of the previous tenant is still there'
Test-That ($null -eq (Connect-InventoryTenant -Tenants @($a, $b) -Tenant $a 6>$null 4>$null)) 'the tool stays connected after a failed sign-in'

# 6) Kaputte Konfiguration: keine Geheimnisse in der Meldung
$bad = Join-Path ([System.IO.Path]::GetTempPath()) ('iw32h-cfg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path (Join-Path $bad 'Config') -Force
try {
    foreach ($text in '{ "packetRoot": "C:\IntuneApps", "tenants": [ { "clientSecret": "TOPSECRET" } ] }', '{ "packetRoot": "", "tenants": [ { "clientSecret": "TOPSECRET" } ] }') {
        [IO.File]::WriteAllText((Join-Path $bad 'Config\config.json'), $text)
        $global:Error.Clear(); $detail = ''
        try { $null = Get-ToolConfig -RootDir $bad } catch { $detail = [string]$_ + (Format-ErrorDetail $_) }
        Test-That ($detail -match 'config\.json' -and $detail -notmatch 'TOPSECRET') "broken config.json: '$detail'"
    }
}
finally { $null = Remove-PackageFolder -Path $bad -PacketRoot ([System.IO.Path]::GetTempPath()) 6>$null }

if ($problems.Count -gt 0) {
    foreach ($p in $problems) { [Console]::WriteLine("FAIL: $p") }
    exit 1
}
[Console]::WriteLine('Graph errors: code, text, request-id and Retry-After shown, throttling retried; no secret in a list, no sign-in with sample values. PASS')
exit 0
