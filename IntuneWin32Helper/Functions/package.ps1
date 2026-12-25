# ============================================================================
#  Pakete: bauen, Paketordner entfernen, verwaiste Ordner.
# ============================================================================

function Remove-PackageFolder {
    <#
        .SYNOPSIS
        Loescht einen Paketordner, aber nur wenn er plausibel ist.

        .DESCRIPTION
        Der Pfad wird aus CSV-Feldern zusammengesetzt ("<Name> - <Version>").
        Sind die Felder leer, entsteht "<packetRoot>\ - " oder die Wurzel selbst -
        ein rekursives Loeschen wuerde dann den gesamten Paketbestand treffen.
        Geprueft wird daher: der Ordner muss echt UNTERHALB der Wurzel liegen,
        einen Namen mit Substanz haben und existieren.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory = $true)][string]$PacketRoot
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw "Refusing to delete: the package folder path is empty."
    }

    $full = [System.IO.Path]::GetFullPath($Path.TrimEnd('\','/'))
    $root = [System.IO.Path]::GetFullPath($PacketRoot.TrimEnd('\','/'))
    $sep  = [System.IO.Path]::DirectorySeparatorChar

    if ($full -eq $root) {
        throw ("Refusing to delete: the path IS the package root ({0}). Check DisplayName/Version in Apps.csv." -f $root)
    }
    if (-not $full.ToLower().StartsWith($root.ToLower() + $sep)) {
        throw ("Refusing to delete: {0} is not below the package root {1}." -f $full, $root)
    }

    $leaf = Split-Path -Leaf $full
    if ([string]::IsNullOrWhiteSpace(($leaf -replace '[-\s]', ''))) {
        throw ("Refusing to delete: the folder name '{0}' carries no app name or version. Check Apps.csv." -f $leaf)
    }
    if (-not (Test-Path -LiteralPath $full)) { return $false }

    Write-Host ("Removing existing package folder: {0}" -f $full) -ForegroundColor Yellow
    Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop   # eine gesperrte Datei ist ein Fehler, kein "schon geloescht"
    return $true
}

function Set-PsadtLogPath {
    <#
        Legt das PSADT-Log in den Ordner der Intune Management Extension (neben deren eigene Logs), statt
        nach %windir%\Logs\Software. Das Muster steht so im Template von PSAppDeployToolkit 4.1.8
        (Config\config.psd1, Toolkit.LogPath). Findet es sich nicht (neues Template), bleibt die Datei
        unveraendert und die Funktion gibt $false zurueck - still im falschen Ordner zu loggen waere schlechter.
    #>
    param([Parameter(Mandatory = $true)][string]$ConfigFile)

    $text = [IO.File]::ReadAllText($ConfigFile)
    $old = 'envWinDir\Logs\Software'
    if (-not $text.Contains($old)) { return $false }
    $text = $text.Replace($old, 'envProgramData\Microsoft\IntuneManagementExtension\Logs')
    $file = Get-Item -LiteralPath $ConfigFile
    $file.Attributes = ($file.Attributes -band -bnot [System.IO.FileAttributes]::ReadOnly)
    $folder = $file.Directory
    $folder.Attributes = ($folder.Attributes -band -bnot [System.IO.FileAttributes]::ReadOnly)
    [IO.File]::WriteAllText($ConfigFile, $text, (New-Object System.Text.UTF8Encoding $true))
    return $true
}

function Move-IntoFolder {
    <#
        .SYNOPSIS
        Verschiebt Dateien und Ordner in einen Zielordner - ganz oder gar nicht.

        .DESCRIPTION
        Move-Item auf einen Ordner ist unter Windows PowerShell 5.1 NICHT atomar: ist darin eine
        Datei offen (FileShare Read, ohne Delete; z. B. der Virenscanner auf der frisch angelegten
        Vorlage), wirft es, hat aber einen Teil schon verschoben. Ohne -ErrorAction Stop liefe der
        Bau dann sogar weiter und packte ein halbes Paket.

        Hier geht jeder Eintrag per [IO.Directory]::Move bzw. [IO.File]::Move - ein Umbenennen,
        das ganz oder gar nicht gelingt. Quelle und Ziel liegen im selben Paketordner, also auf
        demselben Volume. Scheitert ein Eintrag, werden die schon bewegten zurueckgelegt und es
        wird geworfen. Geprueft: Tests/Test-MoveIntoFolder.ps1 (Windows PowerShell 5.1) und
        Invoke-RepoChecks.ps1 Pruefung 49.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Items,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $done = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($item in $Items) {
            $target = Join-Path $Destination $item.Name
            if (Test-Path -LiteralPath $target) { throw "'$target' existiert schon" }
            if ($item.PSIsContainer) { [System.IO.Directory]::Move($item.FullName, $target) }
            else { [System.IO.File]::Move($item.FullName, $target) }
            [void]$done.Add([pscustomobject]@{ From = $item.FullName; To = $target; Dir = [bool]$item.PSIsContainer })
        }
    } catch {
        $reason = $_.Exception.Message
        $stuck = @()
        for ($i = $done.Count - 1; $i -ge 0; $i--) {
            $d = $done[$i]
            try {
                if ($d.Dir) { [System.IO.Directory]::Move($d.To, $d.From) } else { [System.IO.File]::Move($d.To, $d.From) }
            } catch { $stuck += $d.To }
        }
        $state = if ($stuck) { " Nicht zurueckgelegt: $($stuck -join ', ')." } else { ' Alles liegt wieder am alten Platz.' }
        throw "Verschieben nach '$Destination' gescheitert: $reason.$state"
    }
}

function Set-PsadtAppHeader {
    <#
        Traegt Hersteller, Name, Version und Datum in den Kopf von Invoke-AppDeployToolkit.ps1 ein. Die Werte stehen dort in
        einfachen Anfuehrungszeichen: EscapeSingleQuotedStringContent verdoppelt ' und die typografischen Formen, die
        PowerShell ebenso liest ("O'Brien" ergab sonst ein Skript, das erst auf dem Client scheitert). Ersetzt wird
        woertlich (.Replace) - bei -replace waere "$" im Wert ein Gruppenverweis.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [AllowEmptyString()][string]$Publisher = '',
        [Parameter(Mandatory = $true)][string]$AppName,
        [Parameter(Mandatory = $true)][string]$AppVersion
    )
    $quote = { param($text) "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([string]$text) + "'" }
    $lines = foreach ($line in @(Get-Content -LiteralPath $Path)) {
        $line.Replace("AppVendor = ''", 'AppVendor = ' + (& $quote $Publisher)).
            Replace("AppName = ''", 'AppName = ' + (& $quote $AppName)).
            Replace("AppVersion = ''", 'AppVersion = ' + (& $quote $AppVersion)).
            Replace("AppScriptDate = '2000-12-31'", "AppScriptDate = '$(Get-Date -Format 'yyyy-MM-dd')'").
            Replace("AppScriptAuthor = '<author name>'", "AppScriptAuthor = 'IntuneWin32Helper'")
    }
    $lines | Out-File -LiteralPath $Path -Encoding utf8 -Force
}

function Assert-ScriptParses {
    <# Wirft, wenn ein erzeugtes Skript Syntaxfehler hat - sonst meldet der Bau Erfolg und das Paket scheitert auf dem Client. #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) {
        throw ("{0} has {1} syntax error(s), first in line {2}: {3}" -f $Path, @($errors).Count, $errors[0].Extent.StartLineNumber, $errors[0].Message)
    }
}

function Test-PackagePathLength {
    <#
        Grund, warum das Paket unter $PacketRoot nicht angelegt werden kann (Pfad ueber 259 Zeichen), sonst $null. Der laengste
        Pfad entsteht beim Verschieben der PSADT-Vorlage nach in\ - gemessen am installierten Modul, das die Vorlage liefert.
    #>
    param([Parameter(Mandatory = $true)][string]$PackageFolder, [string]$ModuleBase = '', [int]$Limit = 259)
    if (-not $ModuleBase) {
        $module = Get-Module -Name PSAppDeployToolkit -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $module) { $module = Get-Module -ListAvailable -Name PSAppDeployToolkit -ErrorAction SilentlyContinue | Sort-Object Version -Descending | Select-Object -First 1 }
        if (-not $module) { return $null }
        $ModuleBase = $module.ModuleBase
    }
    $base = $ModuleBase.TrimEnd('\')
    $longest = (Get-ChildItem -LiteralPath $base -Recurse -File -Force -ErrorAction SilentlyContinue |
        ForEach-Object { $_.FullName.Length - $base.Length } | Measure-Object -Maximum).Maximum
    $total = $PackageFolder.TrimEnd('\').Length + '\in\PSAppDeployToolkit'.Length + [int]$longest
    if ($total -le $Limit) { return $null }
    return ("The package path would be {0} characters long, Windows allows {1}: shorten DisplayName or Version by {2} characters, or use a shorter packetRoot (Settings)." -f $total, $Limit, ($total - $Limit))
}

function Get-UserFiles {
    <# Der Inhalt von Files\ ohne den Platzhalter der PSADT-Vorlage ("Add Setup Files Here.txt"). #>
    param([Parameter(Mandatory = $true)][string]$Path, [switch]$Recurse)
    return @(Get-ChildItem -LiteralPath $Path -Recurse:$Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer -or $_.Name -notmatch '^Add .* Here\.txt$' })
}

function Get-PackageContentProblem {
    <#
        Passt der Inhalt von Files\ zur Definition? Error: das Paket kann so nicht richtig arbeiten. Warnings: vermutlich ein Versehen,
        typisch nach "New version" (die Zeile uebernimmt ProductCode und Dateinamen der alten Version).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ContentPath,
        [AllowEmptyString()][string]$MsiProductCode = '',
        [AllowEmptyString()][string]$Version = '',
        [AllowEmptyString()][string]$InstallCmd = ''
    )
    $files = @(Get-UserFiles -Path (Join-Path $ContentPath 'Files') -Recurse | Where-Object { -not $_.PSIsContainer })
    $result = [pscustomobject]@{ Error = ''; Warnings = @(); FileCount = $files.Count }

    $msis = @($files | Where-Object { $_.Extension -eq '.msi' })
    if ($MsiProductCode.Trim() -and $msis.Count -gt 0) {
        $found = @($msis | ForEach-Object { $p = Get-MsiProperties -Path $_.FullName; [pscustomobject]@{ Name = $_.Name; Code = [string]$p.ProductCode; Version = [string]$p.ProductVersion } })
        $readable = @($found | Where-Object { $_.Code })
        $match = @($readable | Where-Object { $_.Code -eq $MsiProductCode.Trim() })
        if ($readable.Count -gt 0 -and $match.Count -eq 0) {
            $result.Error = ("MsiProductCode in the definition is {0}, but {1} has {2} (version {3}). Intune would never detect the app and install it again and again. Correct MsiProductCode and Version (Edit, From installer...) and build again; Files\ is kept." -f $MsiProductCode.Trim(), $readable[0].Name, $readable[0].Code, $readable[0].Version)
        }
        elseif ($match.Count -gt 0) {
            $have = $null; $want = $null
            if ([version]::TryParse($match[0].Version, [ref]$have) -and [version]::TryParse($Version.Trim(), [ref]$want) -and $have -lt $want) {
                $result.Error = ("Version in the definition is {0}, but {1} installs {2}. The detection asks for at least {0} and would never find it. Correct Version and build again; Files\ is kept." -f $Version.Trim(), $match[0].Name, $match[0].Version)
            }
        }
    }

    if ($InstallCmd.Trim()) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($InstallCmd, [ref]$null, [ref]$null)
        $names = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value } |
            Where-Object { $_ -match '^[^\\/:*?"<>|]+\.(exe|msi|msix|appx|cmd|bat)$' } | Select-Object -Unique)
        foreach ($name in $names) {
            if (@($files | Where-Object { $_.Name -eq $name }).Count -eq 0 -and -not (Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue)) {
                $result.Warnings += ("InstallCmd uses '{0}', but there is no such file in Files\ ({1})." -f $name, $(if ($files.Count) { ($files | Select-Object -First 5 | ForEach-Object { $_.Name }) -join ', ' } else { 'empty' }))
            }
        }
    }
    return $result
}

function Build-AppPackage {
    <#
        .SYNOPSIS
        Baut das Paket zu einer Definition aus Apps.csv.

        .DESCRIPTION
        Der einzige Weg, ein Paket anzulegen: von "Build" und von "Deploy" (fuer
        Zeilen ohne Paket) gemeinsam benutzt. Gibt den Paketordner zurueck.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$App,
        [Parameter(Mandatory = $true)][string]$PacketRoot,
        [Parameter(Mandatory = $true)][string]$RootDir,
        [Parameter(Mandatory = $true)][string]$ToolVersion,
        [bool]$RemoveExisting = $true
    )

    $AppName = $App.DisplayName
    $AppVersion = $App.Version
    $AppPublisher = $App.Publisher
    $AppNameCombined = $AppName + " - " + $AppVersion
    $SourcePath = "$PacketRoot\$AppNameCombined"
    $ProgramId = $App.ProgramID
    $InstallCmdInternal = $App.InstallCmd
    $UninstallCmdInternal = $App.UninstallCmd
    $winGetParams = $App.WinGetParams -replace "`"",""

    # Vor dem Entfernen des alten Pakets: eine Definition, die nicht gebaut werden kann, soll nichts loeschen.
    # Apps.csv wird auch von Hand bearbeitet - darum dieselben Regeln wie im Editor.
    $problem = Get-AppRecordProblem -Record $App
    if (-not $problem) { $problem = Test-PackagePathLength -PackageFolder $SourcePath }
    if ($problem) { throw $problem }

    Write-Host "Creating PSADT application: $AppNameCombined" -ForegroundColor Cyan
    # Der Installer in Files\ gehoert dem Benutzer: bei einem Neubau derselben Version wandert er mit, statt geloescht zu werden.
    $keptFiles = ''
    if ($RemoveExisting -eq $true) {
        $oldFiles = Join-Path $SourcePath 'in\Files'
        if (@(Get-UserFiles -Path $oldFiles).Count -gt 0) {
            $keptFiles = Join-Path $PacketRoot ('.files-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            [System.IO.Directory]::Move($oldFiles, $keptFiles)
        }
        try { $null = Remove-PackageFolder -Path $SourcePath -PacketRoot $PacketRoot }
        catch {
            if ($keptFiles -and (Test-Path -LiteralPath (Split-Path -Parent $oldFiles)) -and -not (Test-Path -LiteralPath $oldFiles)) { [System.IO.Directory]::Move($keptFiles, $oldFiles) }
            throw ("The existing package folder could not be removed completely (is a file open?): {0}" -f $_.Exception.Message)
        }
    }
    try {
    $null = New-ADTTemplate -Destination $PacketRoot -Name $AppNameCombined

    # Auf die Vorlagen-Dateien warten, die gleich gebraucht werden - nicht pauschal mehrere Sekunden
    # je Paket, die meist umsonst gewartet wuerden.
    $templateReady = $false
    foreach ($attempt in 1..150) {
        if ((Test-Path -LiteralPath "$SourcePath\Invoke-AppDeployToolkit.ps1") -and (Test-Path -LiteralPath "$SourcePath\Config\config.psd1")) { $templateReady = $true; break }
        Start-Sleep -Milliseconds 200
    }
    if (-not $templateReady) { throw "The PSADT template was not created in '$SourcePath' (30 seconds)." }

    # erstellen von \in und \out, move eine ebene tiefer nach \in,
    Write-Host "Moving data to .\in"
    $psadtdirs = @(Get-ChildItem -LiteralPath $SourcePath)
    $null = New-Item -ItemType Directory -Path "$SourcePath\in"
    $null = New-Item -ItemType Directory -Path "$SourcePath\out"
    Move-IntoFolder -Items $psadtdirs -Destination "$SourcePath\in"
    if ($keptFiles) {
        $null = New-Item -ItemType Directory -Path "$SourcePath\in\Files" -Force
        Move-IntoFolder -Items @(Get-UserFiles -Path $keptFiles) -Destination "$SourcePath\in\Files"
        foreach ($rest in @(Get-ChildItem -LiteralPath $keptFiles -Force)) { Remove-Item -LiteralPath $rest.FullName -Force }   # nur noch der Platzhalter
        [System.IO.Directory]::Delete($keptFiles)
        $keptFiles = ''
        Write-Host "Kept the content of Files\ from the previous build." -ForegroundColor Yellow
    }
    }
    finally {
        if ($keptFiles -and (Test-Path -LiteralPath $keptFiles)) { Write-Host ("The content of Files\ of the previous package is in {0}" -f $keptFiles) -ForegroundColor Yellow }
    }

    # PSADT soll in die IME-Logs schreiben
    if (-not (Set-PsadtLogPath -ConfigFile "$SourcePath\in\Config\config.psd1")) {
        Write-Warning "PSADT log path not changed in '$SourcePath\in\Config\config.psd1' (the template looks different than expected) - the PSADT log lands in the default folder, not in the IME logs."
    }

    # für normale Pakete
    # kopieren von detect.ps1 und anpassen
    # Einzige Aufrufer von Write-DetectionScript (Vorlage) und Copy-DetectionScript (fertiges Skript aus Apps.csv).
    $arpSearchName = Get-ArpSearchName -DisplayName $AppName -ArpName ([string]$App.ArpName)
    if (-not [string]::IsNullOrWhiteSpace([string]$App.DetectionScript)) {
        Write-Host ("Copying detection.ps1 from DetectionScript: {0}" -f $App.DetectionScript)
        $null = Copy-DetectionScript -AppFolder $SourcePath -ScriptPath ([string]$App.DetectionScript) -RootDir $RootDir
    }
    else {
        Write-Host "Writing detection.ps1 from template"
        $null = Write-DetectionScript -AppFolder $SourcePath -AppName $AppName -AppVersion $AppVersion -RootDir $RootDir `
            -ProgramId $ProgramId -ArpName $arpSearchName
    }
    # ServiceUI.exe nur fuer Pakete, die Dialoge zeigen sollen (Apps.csv
    # "Interactive"). Dieselbe Entscheidung wie im Installationsbefehl.
    if ((Get-DeployCommandLine -Interactive ([string]$App.Interactive)).NeedsServiceUI) {
        Write-Host "Copying: ServiceUI.exe (Interactive)"
        Copy-Item -LiteralPath "$RootDir\ServiceUI.exe" -Destination "$SourcePath\in"
    }

    # einpflegen von publisher, appname, version ins invoke-AppDeployToolkit.ps1
    # Update der Invoke-AppDeployToolkit.ps1, außer im Fall des Zero-Config Deployment mit 1 single MSI, dann darf hier nichts angepasst werden
    if(-not (ConvertTo-InteractiveFlag -Value ([string]$App.SingleMSI))){
        Write-Host "Copying and customizing: Invoke-AppDeployToolkit.ps1"
        $null = Set-PsadtAppHeader -Path "$SourcePath\in\Invoke-AppDeployToolkit.ps1" -Publisher ([string]$AppPublisher) -AppName $AppName -AppVersion $AppVersion
    }
    if($InstallCmdInternal){
        $null = Insert-Commands -Install $InstallCmdInternal -FilePath "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
    }
    if($UninstallCmdInternal){
        $null = Insert-Commands -Uninstall $UninstallCmdInternal -FilePath "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
    }
    if($AppVersion -eq "LatestAvailable"){
        $InstallCmdInternal = Get-WinGetCommands -type Install -id $ProgramId -wgparams $winGetParams -Architecture ([string]$App.Architecture)
        $UninstallCmdInternal= Get-WinGetCommands -type Uninstall -id $ProgramId -wgparams $winGetParams -Architecture ([string]$App.Architecture)
        $null = Insert-Commands -Install $InstallCmdInternal -FilePath "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
        $null = Insert-Commands -Uninstall $UninstallCmdInternal -FilePath "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
    }

    #App version setzen
    if($AppVersion -eq "LatestAvailable"){
        $desc = "Installed using PSADT and WinGet"
    }
    else{
        $desc = "Installed using PSADT"
    }

    # Logo: ein Pfad, der nie abbricht und nichts zu Dritten hochlaedt.
    $null = Resolve-PackageLogo -AppFolder $SourcePath -AppName $AppName -LogoUrl $App.logoURL -RootDir $RootDir

    foreach ($script in "$SourcePath\in\Invoke-AppDeployToolkit.ps1", "$SourcePath\detection.ps1") {
        $null = Assert-ScriptParses -Path $script
    }

    # Dateien muss weiterhin ein Mensch bereitstellen - fuer eine
    # Nicht-WinGet-App gibt es keine Quelle, aus der das Tool sie holen
    # koennte. Die Befehle dagegen leitet es selbst ab.
    if($AppVersion -ne "LatestAvailable"){
        $present = @(Get-UserFiles -Path "$SourcePath\in\Files")
        if ($present.Count -gt 0) { Write-Host ("Files\ already contains: {0}" -f (($present | Select-Object -First 5 | ForEach-Object { $_.Name }) -join ', ')) -ForegroundColor Yellow }
        Write-Host "ToDo: now add/copy all required files for setup, then press ENTER" -ForegroundColor Cyan
        explorer "$SourcePath\in\Files"
        pause

        $needsEditor = $true
        if(-not $InstallCmdInternal -and -not $UninstallCmdInternal){
            $derived = Get-DerivedInstallCommands -ContentPath "$SourcePath\in" -AppName $arpSearchName
            if($derived){
                Write-Host ("Derived from {0} (engine: {1}):" -f $derived.FileName, $derived.Engine) -ForegroundColor Green
                Write-Host ("  Install:   {0}" -f $derived.Install)
                Write-Host ("  Uninstall: {0}" -f $derived.Uninstall)
                $null = Insert-Commands -Install $derived.Install -FilePath "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
                $null = Insert-Commands -Uninstall $derived.Uninstall -FilePath "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
                # Nur wenn geraten wurde, muss noch jemand draufschauen.
                $needsEditor = -not $derived.Certain
                if($derived.Note){ Write-Host ("  Note: {0}" -f $derived.Note) -ForegroundColor Yellow }
            }
            else{
                Write-Host "No single installer found in Files\ - fill the Install and Uninstall sections by hand." -ForegroundColor Yellow
            }
        }
        else{
            # Apps.csv gibt die Befehle vor, die stehen schon im Skript.
            $needsEditor = $false
        }

        $filled = $false
        if($needsEditor){
            Write-Host "ToDo: check the Install & Uninstall sections, then press ENTER." -ForegroundColor Cyan
            $psadtScript = "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
            $before = [System.IO.File]::ReadAllText($psadtScript)
            Open-ScriptForEditing -Path $psadtScript
            pause
            # Ein Tippfehler soll nicht die ganze Handarbeit kosten: zweimal nachbessern lassen, dann abbrechen
            foreach ($attempt in 1..2) {
                try { Assert-ScriptParses -Path $psadtScript; break }
                catch { Write-Host ("{0}`nToDo: correct it in the editor, save, then press ENTER." -f $_.Exception.Message) -ForegroundColor Yellow; pause }
            }
            $filled = [System.IO.File]::ReadAllText($psadtScript) -cne $before
        }
        else { $filled = $true }
        # Abgeleitete oder von Hand ergaenzte Befehle
        $null = Assert-ScriptParses -Path "$SourcePath\in\Invoke-AppDeployToolkit.ps1"
        $content = Get-PackageContentProblem -ContentPath "$SourcePath\in" -MsiProductCode ([string]$App.MsiProductCode) -Version $AppVersion -InstallCmd ([string]$App.InstallCmd)
        foreach ($warning in $content.Warnings) { Write-Host ("CHECK: {0}" -f $warning) -ForegroundColor Yellow }
        if ($content.Error) { throw $content.Error }
        if ($content.FileCount -eq 0 -and -not $filled) { throw 'Files\ is empty and no install command was entered - this package would install nothing. Put the installer into Files\ and build again.' }
    }

    # deploy.ps1 zuletzt: es macht den Ordner zum Paket ("Ready"). Bricht der Bau vorher ab, gibt es nichts zu veroeffentlichen.
    # Einziger Aufrufer von Write-DeployScript: ein Paket entsteht nur beim Bauen.
    $null = Write-DeployScript -AppFolder $SourcePath -AppName $AppName -AppVersion $AppVersion `
        -Publisher $AppPublisher -Description $desc -RootDir $RootDir -ToolVersion $ToolVersion `
        -Architecture ([string]$App.Architecture) -MinimumOS ([string]$App.MinimumOS) `
        -MsiProductCode ([string]$App.MsiProductCode) -Interactive ([string]$App.Interactive) `
        -DefinitionFingerprint (Get-DefinitionFingerprint -Record $App -RootDir $RootDir)
    $null = Assert-ScriptParses -Path "$SourcePath\deploy.ps1"

    return $SourcePath
}

function Invoke-PackageBuild {
    <#
        Baut die Pakete der uebergebenen Inventarzeilen. Eine Zeile, die scheitert,
        haelt die uebrigen nicht auf. Liefert die gebauten Pakete (AppName,
        AppVersion, FullPath des deploy.ps1) und die Namen der gescheiterten.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Rows,
        [Parameter(Mandatory = $true)][string]$PacketRoot,
        [Parameter(Mandatory = $true)][string]$RootDir,
        [Parameter(Mandatory = $true)][string]$ToolVersion,
        [bool]$RemoveExisting = $true
    )

    $built  = @()
    $failed = @()
    foreach ($row in @($Rows)) {
        try {
            $folder = @(Build-AppPackage -App $row.DefinitionRecord -PacketRoot $PacketRoot -RootDir $RootDir `
                -ToolVersion $ToolVersion -RemoveExisting $RemoveExisting) | Select-Object -Last 1
            $built += [pscustomobject]@{
                AppName    = [string]$row.AppName
                AppVersion = [string]$row.AppVersion
                FullPath   = (Join-Path $folder 'deploy.ps1')
            }
        }
        catch {
            Write-Host ("FAILED: {0} - {1}" -f $row.Key, (Format-ErrorDetail $_)) -ForegroundColor Red
            $failed += [string]$row.Key
        }
    }

    Write-Host ""
    Write-Host ("Build summary: {0} built, {1} failed." -f $built.Count, $failed.Count) -ForegroundColor Cyan
    foreach ($package in $built) { Write-Host ("  OK      {0} - {1}" -f $package.AppName, $package.AppVersion) -ForegroundColor Green }
    foreach ($name in $failed)   { Write-Host ("  FAILED  {0}" -f $name) -ForegroundColor Red }

    return [pscustomobject]@{ Built = @($built); Failed = @($failed) }
}

function Get-PackageFolderSummary {
    <# Dateien und Groesse eines Ordners - fuer die Rueckfrage vor dem Loeschen. #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue)
    $bytes = 0
    foreach ($file in $files) { $bytes += $file.Length }
    return [pscustomobject]@{ Files = $files.Count; Bytes = [long]$bytes }
}

function Remove-AppPackages {
    <#
        .SYNOPSIS
        Loescht die Paketordner der uebergebenen Zeilen (Delete package).

        .DESCRIPTION
        Der einzige Weg dafuer. Ein Paket ist loeschbar, sobald es da ist - mit oder ohne
        Definition (Definition und App in Intune bleiben). Er verweigert, was das Tool nicht
        angelegt hat - der Schutz liegt hier und nicht im Knopf:
          - eine Zeile ohne Paketordner wird uebersprungen,
          - ein Ordner, dessen Name nicht "<Name> - <Version>" ist, wird uebersprungen
            (das hat das Tool nicht angelegt),
          - ein Ordner ohne deploy.ps1 wird uebersprungen,
          - das Loeschen selbst macht Remove-PackageFolder (Ordner muss UNTER der
            Wurzel liegen).
        Die App in Intune bleibt unberuehrt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Rows,
        [Parameter(Mandatory = $true)][string]$PacketRoot
    )

    $removed = @(); $skipped = @(); $failed = @()
    foreach ($row in @($Rows)) {
        $key = [string]$row.Key
        if (-not $row.HasPackage -or -not $row.FullPath)     { $skipped += ("{0}: no package folder" -f $key); continue }

        $folder = Split-Path -Parent ([string]$row.FullPath)
        if ((Split-Path -Leaf $folder) -ne $key)             { $skipped += ("{0}: folder name '{1}' is not '<Name> - <Version>' - not made by this tool" -f $key, (Split-Path -Leaf $folder)); continue }
        if (-not (Test-Path -LiteralPath (Join-Path $folder 'deploy.ps1'))) { $skipped += ("{0}: no deploy.ps1 in the folder" -f $key); continue }
        if (-not (Test-ToolDeployScript -Path (Join-Path $folder 'deploy.ps1'))) { $skipped += ("{0}: deploy.ps1 was not made by this tool" -f $key); continue }

        try {
            if (Remove-PackageFolder -Path $folder -PacketRoot $PacketRoot) { $removed += $key }
            else { $skipped += ("{0}: folder already gone" -f $key) }
        }
        catch { $failed += ("{0}: {1}" -f $key, (Format-ErrorDetail $_)) }
    }
    return [pscustomobject]@{ Removed = @($removed); Skipped = @($skipped); Failed = @($failed) }
}
