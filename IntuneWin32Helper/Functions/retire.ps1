# ============================================================================
#  Remove from Intune (intern Retire): Apps in Intune loeschen (Plan, Zuweisungen, Loeschen mit Nachlesen).
# ============================================================================

function Get-RetirePlan {
    <#
        .SYNOPSIS
        Welche Apps in Intune gehoeren zu den Zeilen: Name UND Version.

        .DESCRIPTION
        Reine Funktion ueber den Zustand der Inventarzeilen (IntuneSame) - pruefbar ohne
        Tenant. Die Ids, die spaeter geloescht werden, kommen NUR von hier: aus dem
        frisch gelesenen Tenant-Stand, ueber Name und Version der Zeile. Eine andere Version
        derselben App ist nie dabei. Mehrere Treffer (Dubletten) sind alle dabei und werden
        in der Rueckfrage einzeln genannt.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Rows)

    foreach ($row in @($Rows)) {
        if ([string]$row.Intune -eq 'not checked') {
            throw ("The Intune state of '{0}' was not read - nothing can be retired without it." -f $row.Key)
        }
        # Fremde Apps (ohne den Vermerk dieses Werkzeugs) loescht dieser Weg nie, auch nicht, wenn es hier eine Definition
        # mit gleichem Namen und gleicher Version gibt. Geprueft wird jede App einzeln.
        $all  = @(@($row.IntuneSame) | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.id) })
        $ours = @($all | Where-Object { Test-IntuneAppCreatedByTool -App $_ })
        $protected = ($all.Count -gt 0 -and $ours.Count -eq 0)
        $apps = @($ours | ForEach-Object {
            [pscustomobject]@{
                Id         = [string]$_.id
                Name       = [string]$_.displayName
                Version    = [string]$_.displayVersion
                Created    = [string]$_.createdDateTime
                HasContent = (Test-IntuneAppHasContent -App $_)
            }
        })
        [pscustomobject]@{
            Key    = [string]$row.Key
            Row    = $row
            Apps   = $apps
            Foreign = ($all.Count - $ours.Count)
            Reason = $(if ($protected) { 'not created by this tool - not retired from here' } elseif ($apps.Count -eq 0) { 'no app with this name and version in Intune' } else { '' })
        }
    }
}

function Get-TenantAppAssignmentInfo {
    <#
        Zuweisungen einer App - fuer die Rueckfrage vor dem Loeschen. Known = $false heisst: nicht
        sicher (kein Token, Graph-Fehler) - die Rueckfrage sagt dann "could not be read" statt "0".

        Direkt ueber Graph, NICHT ueber Get-IntuneWin32AppAssignment: das Modul (1.5.0) meldet fuer
        eine App mit einer "alle Benutzer"-Zuweisung unter Umstaenden KEINE Zuweisung, waehrend Graph
        sie liefert. Eine Rueckfrage vor dem Loeschen, die "0" sagt, obwohl es eine
        gibt, ist schlimmer als keine Zahl. Das Token ist das des Moduls ($global:AuthenticationHeader,
        gesetzt von Connect-MSIntuneGraph).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Id)

    $header = $global:AuthenticationHeader
    if (-not $header) { return [pscustomobject]@{ Count = 0; Known = $false } }

    try {
        $count = 0
        $uri = 'https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/{0}/assignments' -f $Id
        $pages = 0
        while ($uri -and $pages -lt 20) {
            $response = Invoke-ToolGraphRequest -Uri $uri -Headers $header
            $count += @($response.value).Count
            $uri = [string]$response.'@odata.nextLink'
            $pages++
        }
        return [pscustomobject]@{ Count = $count; Known = ($pages -lt 20) }
    }
    catch {
        return [pscustomobject]@{ Count = 0; Known = $false }
    }
}

function Format-RetireTargets {
    <# Der Text der Rueckfrage: je Zeile die Apps in Intune mit Id, Datum, Inhalt und Zuweisungen. #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Targets)

    $lines = @()
    foreach ($target in @($Targets)) {
        $head = [string]$target.Key
        if ($target.Apps.Count -gt 1) { $head += ('   <- {0} apps with this name and version, ALL are deleted' -f $target.Apps.Count) }
        $lines += $head
        if ($target.Foreign -gt 0) { $lines += ('    ({0} more app(s) with this name and version were not created by this tool and stay)' -f $target.Foreign) }
        foreach ($app in $target.Apps) {
            $info   = Get-TenantAppAssignmentInfo -Id $app.Id
            $assign = $(if ($info.Known) { 'assignments: {0}' -f $info.Count } else { 'assignments: could not be read' })
            $lines += ('    {0}   created {1}   {2}   {3}' -f $app.Id, $(if ($app.Created) { $app.Created } else { '?' }), $(if ($app.HasContent) { 'with content' } else { 'NO CONTENT' }), $assign)
        }
    }
    return ($lines -join "`n")
}

function Remove-TenantWin32Apps {
    <#
        .SYNOPSIS
        Loescht Apps in Intune und PRUEFT, dass sie weg sind.

        .DESCRIPTION
        Remove-IntuneWin32App wirft bei einem Fehler nicht, sondern warnt nur (Modulquelle 1.5.0:
        catch -> Write-Warning). "Kommando lief durch" heisst also nicht "App ist weg" - auch ein
        Loeschversuch mit 403 sieht von aussen wie "gesendet" aus. Darum liest diese Funktion die
        Tenant-Liste danach neu und meldet je App:
          Removed      die Id steht nicht mehr in der Liste
          StillListed  die Id steht noch drin (Detail: die Warnung des Moduls)
          Failed       der Aufruf selbst scheiterte
          Unverified   die Liste liess sich danach nicht lesen
        Der EINZIGE Ort, an dem Apps in Intune geloescht werden.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Apps)   # Objekte mit Id und Key

    $results   = @()
    $attempted = @()
    foreach ($app in @($Apps)) {
        $id = [string]$app.Id
        if ([string]::IsNullOrWhiteSpace($id)) {
            $results += [pscustomobject]@{ Id = $id; Key = [string]$app.Key; State = 'Failed'; Detail = 'no app id' }
            continue
        }
        try {
            $warnings = Invoke-IntuneModuleCall -Label 'Remove-IntuneWin32App' -Operation {
                $removeWarning = $null
                $null = Remove-IntuneWin32App -ID $id -WarningAction SilentlyContinue -WarningVariable removeWarning
                @($removeWarning)
            }
            $attempted += [pscustomobject]@{ Id = $id; Key = [string]$app.Key; Detail = (@(@($warnings) | Where-Object { $_ }) -join ' ') }
        }
        catch {
            $results += [pscustomobject]@{ Id = $id; Key = [string]$app.Key; State = 'Failed'; Detail = (Format-ErrorDetail $_) }
        }
    }

    if ($attempted.Count -gt 0) {
        $after = Read-TenantWin32Apps
        foreach ($item in $attempted) {
            if ($null -eq $after) {
                $results += [pscustomobject]@{ Id = $item.Id; Key = $item.Key; State = 'Unverified'; Detail = 'the tenant could not be read afterwards' }
            }
            elseif (@(@($after) | Where-Object { [string]$_.id -eq $item.Id }).Count -gt 0) {
                $results += [pscustomobject]@{ Id = $item.Id; Key = $item.Key; State = 'StillListed'; Detail = $item.Detail }
            }
            else {
                $results += [pscustomobject]@{ Id = $item.Id; Key = $item.Key; State = 'Removed'; Detail = '' }
            }
        }
    }
    return @($results)
}

function Write-RetireSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Results)
    $removed = @(@($Results) | Where-Object { $_.State -eq 'Removed' })
    $other   = @(@($Results) | Where-Object { $_.State -ne 'Removed' })
    Write-Host ""
    Write-Host ("Retire summary: {0} removed, {1} not removed." -f $removed.Count, $other.Count) -ForegroundColor Cyan
    foreach ($x in $removed) { Write-Host ("  REMOVED      {0}  {1}" -f $x.Key, $x.Id) -ForegroundColor Green }
    foreach ($x in $other)   { Write-Host ("  {0,-12} {1}  {2}  {3}" -f $x.State.ToUpper(), $x.Key, $x.Id, $x.Detail) -ForegroundColor Red }
    if ($other.Count -gt 0) { Write-Host "Check the apps that were not removed in the Intune portal." -ForegroundColor Yellow }
}

function Invoke-InventoryRetire {
    <#
        .SYNOPSIS
        Remove from Intune aus dem Hauptfenster: die Apps der gewaehlten Zeilen in Intune loeschen.

        .DESCRIPTION
        Loescht in Intune, nichts sonst: Definition (Apps.csv) und Paketordner bleiben. Die Ids
        kommen aus dem FRISCH gelesenen Tenant-Stand (Name und Version der Zeile), nie aus dem
        Fenster. Vor dem Loeschen steht die Rueckfrage mit jeder einzelnen App (Id, Datum, Inhalt,
        Zuweisungen); die Zuweisungen werden bewusst mit geloescht. Standardantwort der
        Rueckfrage ist Nein. Scheitert das Lesen des Tenants, passiert nichts.
        -Ask ist die Rueckfrage (Text, Tasten) -> 'Yes' | 'No'; Tests ersetzen sie.
        Gibt $null zurueck, wenn nichts geloescht wurde, sonst die Ergebnisse je App.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Selection,
        [Parameter(Mandatory = $true)][string]$RootDir,
        [Parameter(Mandatory = $true)][string]$PacketRoot,
        [string]$TenantName = '',
        [scriptblock]$Ask = { param($Text, $Buttons) Show-ConfirmDialog -Text $Text -Title 'Remove from Intune' -Buttons $Buttons -Icon Warning -Default $(if ($Buttons -eq 'YesNo') { 'No' } else { 'OK' }) }
    )

    $keys = @(@($Selection) | ForEach-Object { [string]$_.Key })

    $fresh = Read-TenantWin32Apps
    if ($null -eq $fresh) {
        Write-Host "The apps in the tenant could not be read - nothing was retired." -ForegroundColor Yellow
        return $null
    }
    $definitions = @(Read-AppsCsv -RootDir $RootDir)
    $inventory   = @(Get-AppInventory -Definitions $definitions -PacketRoot $PacketRoot -RootDir $RootDir -IntuneApps $fresh)
    $rows    = @($inventory | Where-Object { $keys -contains $_.Key })
    $targets = @(Get-RetirePlan -Rows $rows | Where-Object { $_.Apps.Count -gt 0 })
    if ($targets.Count -eq 0) {
        $null = & $Ask 'None of the selected rows has an app with this name and version in Intune that was created by this tool.' 'OK'
        return $null
    }

    $count = (@($targets | ForEach-Object { $_.Apps.Count }) | Measure-Object -Sum).Sum
    $text = ("Tenant: {2}`n`nDelete {0} app(s) in Intune?`n`n{1}`n`nThe apps AND their assignments are deleted in Intune. This cannot be undone.`nThe definition in Apps.csv and the package folder stay, so the app can be published again - without its assignments." -f $count, (Format-RetireTargets -Targets $targets), $(if ($TenantName) { $TenantName } else { '(unknown)' }))
    if ([string](& $Ask $text 'YesNo') -ne 'Yes') {
        Write-Host "Retire cancelled - nothing was changed." -ForegroundColor Yellow
        return $null
    }

    $apps = @($targets | ForEach-Object { $key = $_.Key; $_.Apps | ForEach-Object { [pscustomobject]@{ Id = $_.Id; Key = $key } } })
    $results = @(Remove-TenantWin32Apps -Apps $apps)
    Write-RetireSummary -Results $results
    return $results
}
