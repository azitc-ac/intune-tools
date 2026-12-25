# ============================================================================
#  Kern: Dialog-Rueckgaben, Aufruf von Modulfunktionen, Konfiguration, Protokoll, Fehlermeldungen,
#  Tenant-Anmeldung und die Voraussetzungspruefung. Alles, was fast jede andere Datei braucht.
# ============================================================================

function Get-DialogSelection {
    <#
        .SYNOPSIS
        Liefert nur die echten Datensaetze einer Dialog-Rueckgabe.

        .DESCRIPTION
        WPF-Methoden wie UIElementCollection.Add() geben den Einfuege-Index (int)
        zurueck. Wird dieser Wert in einer Funktion nicht unterdrueckt, landet er
        im Ausgabestrom und vermischt sich mit dem eigentlichen Ergebnis. Die
        Dialoge unterdruecken das selbst ([void] vor jedem .Add()); diese
        Funktion ist die einzige Stelle, die das Ergebnis zusaetzlich absichert,
        statt an jeder Aufrufstelle eigene Filter zu pflegen.
    #>
    param($Value)

    if ($null -eq $Value) { return @() }
    return @($Value | Where-Object { $_ -is [System.Management.Automation.PSCustomObject] })
}

function Get-SingleDialogSelection {
    <#
        Wie Get-DialogSelection, liefert aber hoechstens einen Datensatz - fuer
        Dialoge, bei denen genau eine Auswahl gemeint ist (z.B. der Tenant).
    #>
    param($Value)
    return (Get-DialogSelection -Value $Value | Select-Object -First 1)
}

function Test-IntuneAccessToken {
    <#
        Kapselt Test-AccessToken aus dem Modul IntuneWin32App. Fehlt das Cmdlet
        oder wirft es, gilt "kein gueltiger Token" - dann wird neu angemeldet,
        statt den Lauf abzubrechen.
    #>
    if (-not (Get-Command -Name Test-AccessToken -ErrorAction SilentlyContinue)) { return $false }
    try   { return [bool](Invoke-IntuneModuleCall -Label 'Test-AccessToken' -Operation { Test-AccessToken }) }
    catch { return $false }
}

function Invoke-IntuneModuleCall {
    <#
        .SYNOPSIS
        Einziger Weg, ein Cmdlet des Moduls IntuneWin32App aufzurufen.

        .DESCRIPTION
        Das Modul beendet mehrere Fehlerpfade mit "Write-Warning ...; break"
        statt mit throw (1.5.0: Add-IntuneWin32App kein Token / Body abgelehnt,
        Get-IntuneWin32App und Update-IntuneWin32AppPackageFile kein Token,
        Get-IntuneWin32AppMetaData). Ein break ohne umschliessende Schleife sucht
        sich die naechste Schleife beim AUFRUFER - try/catch faengt es nicht:
          - im deploy.ps1 liefe der Guard "Upload FAILED" dann nie, und die
            foreach-Schleife eines Stapellaufs endete stillschweigend - die
            restlichen Apps wuerden nicht versucht, die Zusammenfassung meldete
            "0 succeeded, 0 failed";
          - im Hauptprogramm wuerde es die while-Schleife des Startskripts
            beenden und damit das ganze Tool schliessen.
        Die do/while($false)-Huelle hier faengt das break ab; ein so beendeter
        Aufruf wird zur Exception, die die Aufrufer schon behandeln.

        Zweitens laeuft der Aufruf unter der InvariantCulture. IntuneWin32App
        1.5.0 liest das Token-Ablaufdatum per
        [DateTimeOffset]::Parse($Global:AccessToken.ExpiresOn.ToString(), InvariantCulture, ...)
        - ToString() formatiert aber in der Kultur des Rechners. Unter de-DE
        ("28.09.2026 10:20:17 +00:00") wirft das ab dem 13. eines Monats, bis zum
        12. vertauscht es still Tag und Monat. Da Invoke-MSGraphOperation vor
        JEDEM Graph-Aufruf Test-AccessToken ruft, scheitert auf einem deutschen
        Windows ohne diese Huelle jeder Upload schon an der Abfrage vorhandener
        Apps. check-prereqs installiert die neueste Modulversion, deshalb muss
        das hier unabhaengig von der Modulversion abgefangen werden.

        .PARAMETER Operation
        Der Aufruf als Scriptblock, z.B. { Get-IntuneWin32App -DisplayName $n }.

        .PARAMETER Label
        Name fuer die Fehlermeldung, ueblicherweise das Cmdlet.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Operation,
        [Parameter(Mandatory = $true)][string]$Label
    )

    # Eigene, unverwechselbare Namen: der Scriptblock sieht die Variablen dieser
    # Funktion (dynamischer Gueltigkeitsbereich) und darf keine davon verdecken.
    $intuneModuleCallDone    = $false
    $intuneModuleCallResult  = $null
    $intuneModuleCallCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
    do {
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::InvariantCulture
            $intuneModuleCallResult = & $Operation
            $intuneModuleCallDone   = $true
        }
        finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $intuneModuleCallCulture
        }
    } while ($false)

    if (-not $intuneModuleCallDone) {
        throw ("{0} was aborted inside the IntuneWin32App module (see the warning above) - no result." -f $Label)
    }
    return $intuneModuleCallResult
}

function Get-ToolConfigPath {
    <#
        .SYNOPSIS
        Liefert den Pfad zur config.json und legt sie beim ersten Start an.

        .DESCRIPTION
        Config\config.json ist nicht versioniert, weil sie clientSecret im
        Klartext aufnimmt. In einem frischen Clone fehlt sie deshalb und wird
        hier einmalig aus Config\config.sample.json erzeugt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RootDir
    )

    $configPath = Join-Path (Join-Path $RootDir "Config") "config.json"
    if (Test-Path -LiteralPath $configPath) { return $configPath }

    $samplePath = Join-Path (Join-Path $RootDir "Config") "config.sample.json"
    if (-not (Test-Path -LiteralPath $samplePath)) {
        throw "Neither Config\config.json nor Config\config.sample.json found under $RootDir"
    }

    Write-Host "Config\config.json not found - creating it from Config\config.sample.json." -ForegroundColor Yellow
    Copy-Item -LiteralPath $samplePath -Destination $configPath
    Write-Host "Fill in tenants and packetRoot before deploying (gear icon in the start dialog)." -ForegroundColor Yellow

    return $configPath
}

function Get-ToolConfig {
    <#
        Einziger Lesepfad fuer die Konfiguration. start-IntuneWin32Helper.ps1,
        das Hauptfenster und das erzeugte deploy.ps1 benutzen ausschliesslich diese
        Funktion - sonst driften Pfad, Kodierung und das Anlegen der Datei.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RootDir
    )

    $configPath = Get-ToolConfigPath -RootDir $RootDir
    # Die Meldung von ConvertFrom-Json (5.1) zitiert den ganzen Text, also auch clientSecret - und sie stuende im Transcript.
    $config = $null
    try { $config = Get-Content -Raw -LiteralPath $configPath -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json }
    catch [System.ArgumentException] { }
    if ($config -isnot [System.Management.Automation.PSCustomObject]) {
        throw ("{0} is not valid JSON - a common cause is a single backslash in packetRoot (write C:\\IntuneApps). Correct the file, or delete it to start again from config.sample.json." -f $configPath)
    }
    if ([string]::IsNullOrWhiteSpace([string]$config.packetRoot)) {
        throw ("packetRoot is empty in {0} - enter the folder for the packages, for example C:\\IntuneApps." -f $configPath)
    }
    return $config
}

function Start-ToolTranscript {
    <#
        .SYNOPSIS
        Startet das Sitzungsprotokoll und stellt das Logs-Verzeichnis sicher.

        .DESCRIPTION
        Logs\ ist nicht versioniert und existiert in einem frischen Clone nicht.
        Ob Start-Transcript ein fehlendes Verzeichnis selbst anlegt, haengt von
        der PowerShell-Version ab (7.4 legt es an) - hier wird es ausdruecklich
        angelegt, damit das Verhalten nicht davon abhaengt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RootDir
    )

    $logDir = Join-Path $RootDir "Logs"
    if (-not (Test-Path -LiteralPath $logDir)) {
        $null = New-Item -Path $logDir -ItemType Directory -Force
    }

    $logPath = Join-Path $logDir ((Get-Date -Format "yyyy-MM-dd_HH-mm-ss") + ".log")
    Start-Transcript -Path $logPath | Out-Null
    return $logPath
}

# Eine Fehlermeldung mit der Stelle, von der sie kommt. "Cannot validate argument" sagt nicht, welcher der vielen
# Aufrufe eines Laufs sie ausgeloest hat; Datei und Zeile stehen im ErrorRecord und kosten nichts.
# Fehler aus dem Intune-Modul bleiben sonst anonym.
function Get-HttpErrorInfo {
    <#
        Was ein HTTP-Fehler ueber die Ausnahme hinaus sagt: Status, Graph-Fehlercode und -Text, request-id, Retry-After (Sekunden).
        $null, wenn der Fehler keine Antwort traegt. Windows PowerShell 5.1 zeigt sonst nur "(403) Unzulaessig".
    #>
    param([Parameter(Mandatory = $true)]$ErrorRecord)

    $property = $ErrorRecord.Exception.PSObject.Properties['Response']
    if (-not $property -or -not $property.Value) { return $null }
    $response = $property.Value

    $body = ''
    if ($ErrorRecord.ErrorDetails) { $body = [string]$ErrorRecord.ErrorDetails.Message }
    if (-not $body) {
        try {
            $stream = $response.GetResponseStream()
            if ($stream.CanSeek) { $stream.Position = 0 }
            $body = (New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)).ReadToEnd()
        }
        catch { $body = '' }
    }
    $code = ''; $text = ''
    try {
        $graphError = ($body | ConvertFrom-Json).error
        if ($graphError -is [string]) { $code = $graphError }
        elseif ($graphError) { $code = [string]$graphError.code; $text = [string]$graphError.message }
        # Intune verpackt den eigentlichen Text oft noch einmal als JSON
        if ($text.TrimStart().StartsWith('{')) { $inner = $text | ConvertFrom-Json; if ($inner.Message) { $text = [string]$inner.Message } }
    }
    catch { }

    $requestId = ''; $retryAfter = $null
    try { $requestId = [string]$response.Headers['request-id'] } catch { }
    try { $header = [string]$response.Headers['Retry-After']; if ($header -match '^\d{1,6}$') { $retryAfter = [int]$header } } catch { }

    return [pscustomobject]@{ Status = [int]$response.StatusCode; Code = $code; Text = $text; RequestId = $requestId; RetryAfter = $retryAfter }
}

function Invoke-ToolGraphRequest {
    <#
        Ein direkter Graph-Aufruf des Tools (GET oder PATCH - beide duerfen wiederholt werden). Bei 429, 502, 503 und 504 bis zu
        drei Versuche; gewartet wird, was Retry-After sagt, hoechstens 30 Sekunden (das Fenster steht so lange).
    #>
    param(
        [ValidateSet('Get', 'Patch')][string]$Method = 'Get',
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)]$Headers,
        [byte[]]$Body,
        [int]$MaxAttempts = 3
    )
    $request = @{ Method = $Method; Uri = $Uri; Headers = $Headers; ErrorAction = 'Stop' }
    if ($Body) { $request.Body = $Body; $request.ContentType = 'application/json; charset=utf-8' }
    for ($attempt = 1; ; $attempt++) {
        try { return Invoke-RestMethod @request }
        catch {
            $info = Get-HttpErrorInfo -ErrorRecord $_
            if (-not $info -or $info.Status -notin 429, 502, 503, 504 -or $attempt -ge $MaxAttempts) { throw }
            $wait = if ($null -ne $info.RetryAfter) { [Math]::Min(30, $info.RetryAfter) } else { 2 * $attempt }
            Write-Host ("Graph answered {0}, attempt {1} of {2} - waiting {3} s" -f $info.Status, $attempt, $MaxAttempts, $wait) -ForegroundColor Yellow
            Start-Sleep -Seconds $wait
        }
    }
}

function Format-ErrorDetail {
    param([Parameter(Mandatory = $true)]$ErrorRecord)

    $message = [string]$ErrorRecord.Exception.Message
    $http = Get-HttpErrorInfo -ErrorRecord $ErrorRecord
    if ($http) {
        if ($http.Code -or $http.Text) { $message += ' ' + (@($http.Code, $http.Text) -ne '' -join ': ') }
        if ($http.Status -eq 403) { $message += ' - check the permissions of the app registration ("Check tenant" lists what is missing)' }
        if ($null -ne $http.RetryAfter) { $message += " [retry after $($http.RetryAfter) s]" }
        if ($http.RequestId) { $message += " [request-id $($http.RequestId)]" }
    }
    $info    = $ErrorRecord.InvocationInfo
    if ($info -and $info.ScriptName) {
        return ('{0} ({1}:{2})' -f $message, (Split-Path -Leaf $info.ScriptName), $info.ScriptLineNumber)
    }
    return $message
}

function Write-DeploymentSummary {
    <#
        .SYNOPSIS
        Fasst das Ergebnis eines Deploy-Laufs zusammen.

        .DESCRIPTION
        Add-IntuneWin32App wirft bei einem fehlgeschlagenen Upload keine Exception,
        sondern warnt nur. Das erzeugte deploy.ps1 prueft das Ergebnis und wirft
        deshalb selbst; hier wird der Fehlschlag aufgefangen, damit ein Bulk-Lauf
        weiterlaeuft, und am Ende sichtbar aufgelistet. Ohne diese Ausgabe geht ein
        Fehlschlag zwischen hunderten Zeilen Verbose-Ausgabe unter.
    #>
    [CmdletBinding()]
    param(
        [string[]]$Succeeded = @(),
        [string[]]$Failed = @(),
        # "<Name> - <Version>: <Grund>" - Apps, die der Plan bewusst nicht angefasst hat.
        [string[]]$Skipped = @()
    )

    $okCount   = @($Succeeded).Count
    $failCount = @($Failed).Count
    $skipCount = @($Skipped).Count

    Write-Host ""
    Write-Host ("Deployment summary: {0} succeeded, {1} failed, {2} skipped." -f $okCount, $failCount, $skipCount) -ForegroundColor Cyan
    foreach ($name in $Succeeded) { Write-Host ("  OK      {0}" -f $name) -ForegroundColor Green }
    foreach ($name in $Failed)    { Write-Host ("  FAILED  {0}" -f $name) -ForegroundColor Red }
    foreach ($name in $Skipped)   { Write-Host ("  SKIPPED {0}" -f $name) -ForegroundColor Yellow }

    if ($failCount -gt 0) {
        Write-Host "A failed upload of a NEW app can leave an entry without content (shown as 'no content') - remove that entry. An app that was to be UPDATED stays: do not remove it, its assignments would be lost - publish it again." -ForegroundColor Yellow
    }
}

function Initialize-IntuneConnection {
    <#
        .SYNOPSIS
        Waehlt den Ziel-Tenant und stellt die Anmeldung an Intune Graph sicher.

        .DESCRIPTION
        Der EINZIGE Pfad fuer Tenant-Auswahl und Anmeldung: das Hauptfenster
        (Connect-InventoryTenant) und das erzeugte deploy.ps1 rufen ausschliesslich diese
        Funktion. Ein Auswahldialog erscheint nur, wenn noch kein Tenant bekannt
        ist. Wird ein bereits gewaehlter Tenant uebergeben, laeuft auch eine
        noetige Neuanmeldung (abgelaufener Token) ohne Rueckfrage durch.
    #>
    [CmdletBinding()]
    param(
        # Bereits gewaehlter Tenant. Fehlt er, wird genau einmal gefragt.
        $Tenant,

        # Auswahlliste, ueblicherweise $config.tenants
        [Parameter(Mandatory = $true)]
        $Tenants,

        # Erzwingt eine Neuanmeldung, auch bei noch gueltigem Token
        [switch]$Force
    )

    $Tenant = Get-SingleDialogSelection -Value $Tenant

    if (-not $Tenant) {
        Write-Host "Show tenant selection dialog"
        $Tenant = Get-SingleDialogSelection -Value (Open-SelectDialog -data @($Tenants) -title "Select Tenant" -size small)
    }

    if (-not $Tenant) {
        throw "No tenant selected - aborting."
    }

    # Ein gueltiges Token zaehlt nur, wenn es mit genau diesem Eintrag geholt wurde (Name, App, Secret).
    $entry = '{0}|{1}|{2}' -f $Tenant.name, $Tenant.appid, $Tenant.clientSecret
    if ($Force -or $global:IntuneWin32HelperTokenEntry -cne $entry -or (-not (Test-IntuneAccessToken))) {
        $placeholder = Get-TenantPlaceholder -Tenant $Tenant
        if ($placeholder) { throw ("Tenant '{0}' still has the sample values ({1}) - fill it in under Settings (gear icon), tab Tenants." -f $Tenant.name, $placeholder) }
        Write-Host ("Authenticating against tenant [{0}]" -f $Tenant.name)
        # Connect-MSIntuneGraph (1.5.0) wirft bei einem Fehler nicht, es meldet ihn nur. Bliebe das alte Token stehen, zeigte
        # das Fenster den neuen Tenant und arbeitete im alten weiter. Darum: vorher leeren, nachher pruefen.
        $global:IntuneWin32HelperTokenEntry = $null
        $global:AuthenticationHeader = $null
        $global:AccessToken = $null
        $global:AccessTokenTenantID = $null
        $said = @{ Warnings = @(); Errors = @() }
        $null = Invoke-IntuneModuleCall -Label 'Connect-MSIntuneGraph' -Operation {
            $signInWarnings = $null; $signInErrors = $null
            Connect-MSIntuneGraph -TenantID $Tenant.name -ClientId $Tenant.appid -ClientSecret $Tenant.clientSecret -Verbose `
                -WarningAction SilentlyContinue -WarningVariable signInWarnings -ErrorAction SilentlyContinue -ErrorVariable signInErrors
            $said.Warnings = @($signInWarnings); $said.Errors = @($signInErrors)
        }
        if (-not $global:AuthenticationHeader) {
            $global:AccessToken = $null
            $why = (@($said.Errors) + @($said.Warnings) | ForEach-Object { ([string]$_ -replace '\s+', ' ').Trim() } | Where-Object { $_ } | Select-Object -Unique) -join ' '
            if (-not $why) { $why = 'the module returned no token and no reason' }
            if ($Tenant.clientSecret) { $why = $why.Replace([string]$Tenant.clientSecret, '***') }
            throw ("Sign-in to tenant '{0}' failed: {1}" -f $Tenant.name, $why)
        }
        $global:IntuneWin32HelperTokenEntry = $entry
    }
    else {
        Write-Host ("Access token still valid for tenant [{0}]." -f $Tenant.name)
    }

    return $Tenant
}

function Get-TenantPlaceholder {
    <# Welche Angaben des Tenant-Eintrags noch aus config.sample.json stammen, sonst ein leerer Text. #>
    param($Tenant)
    $found = @()
    if ([string]$Tenant.name -in 'xyz.onmicrosoft.com', 'other tenant 1') { $found += 'name' }
    if ([string]$Tenant.appid -match '^(.)\1{7}-\1{4}-\1{4}-\1{4}-\1{12}$') { $found += 'appid' }
    if ([string]$Tenant.clientSecret -eq 'some generated secret') { $found += 'clientSecret' }
    return ($found -join ', ')
}

function Test-ModuleFolderPresent {
    <#
        Ob ein Modul in einem Ordner von $env:PSModulePath liegt (Ordner mit dem Modulnamen, darin eine
        .psd1 - direkt oder in einem Versionsordner). Ein paar Dateizugriffe statt einer Abfrage der
        PowerShellGet-Registrierung: Get-InstalledModule und Get-Module -ListAvailable brauchen
        Sekunden, das hier wenige Millisekunden.
    #>
    param([Parameter(Mandatory = $true)][string]$Name)

    foreach ($path in @($env:PSModulePath -split ';' | Where-Object { $_ })) {
        $folder = Join-Path $path $Name
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
        if (Get-ChildItem -LiteralPath $folder -Filter '*.psd1' -Recurse -Depth 1 -File -ErrorAction SilentlyContinue | Select-Object -First 1) { return $true }
    }
    return $false
}

function check-prereqs{
    # Einmal je Prozess: das Hauptprogramm prueft beim Start; jedes deploy.ps1 laeuft im selben
    # Prozess und braucht die Pruefung nicht erneut (sie kostet sonst Sekunden je App).
    if ($global:IntuneWin32HelperPrereqsChecked) { return }

    Write-Host "Checking required PowerShell modules"
    $requiredmodules=@(
        "IntuneWin32App"
        "Microsoft.WinGet.Client"
        "PSAppDeployToolkit"
    )
    $installedmodules = $null
    foreach($requiredmodule in $requiredmodules){
        if (Test-ModuleFolderPresent -Name $requiredmodule){
            Write-Host "Required module [$requiredmodule] detected." -ForegroundColor Green
            continue
        }
        # Nicht im Modulpfad gefunden: die genaue (langsame) Abfrage entscheidet.
        if ($null -eq $installedmodules) { $installedmodules = @((Get-InstalledModule -ErrorAction SilentlyContinue).Name) }
        if ($installedmodules -notcontains $requiredmodule){
            Write-Host "Required module [$requiredmodule] not detected - installing..." -ForegroundColor Yellow
            Install-Module $requiredmodule -Force -Scope CurrentUser
        }
        else{
            Write-Host "Required module [$requiredmodule] detected." -ForegroundColor Green
        }
    }
    $global:IntuneWin32HelperPrereqsChecked = $true
    #end function
}
