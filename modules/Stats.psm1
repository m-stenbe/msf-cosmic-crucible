# Stats.psm1 -- CSV loading, stat lookup, tier comparison

function Load-Tier {
    # Loads the base stat CSV (GT21, 7Y, Stark 1, no passives) and scales
    # to the requested tier. The CSV is at 7 Yellow Stars = x1.00 reference.
    # Tier "5d" scales up by x4.00 (7RS+5D). Tier "3d" scales by x3.00.
    # After scaling, applies GT21 gear set CC/CD flat bonuses (+30 CC, +20 CD).
    # Speed, Block, Dodge, Accuracy are never scaled.
    param([string]$Tier = "5d")
    $path = Join-Path $PSScriptRoot "..\data\hero-stat-list-7yellow-starktech1-no-passives-g21-level110.csv"
    if (-not (Test-Path $path)) {
        Write-Host "ERROR: CSV not found at $path" -ForegroundColor Red
        return @()
    }

    # CSV headers may contain non-breaking spaces (\xA0) or BOM.
    # Parse manually to avoid ConvertFrom-Csv's "member already present" bug in PS 5.1.
    $nbsp = [char]0x00A0
    $bom  = [char]0xFEFF
    $lines = Get-Content -Path $path -Encoding UTF8 |
             Where-Object { $_.Trim() -ne '' } |
             ForEach-Object { ($_ -replace $nbsp, '') -replace $bom, '' }

    $headers = $lines[0] -split ',' | ForEach-Object { $_.Trim() }

    $data = $lines[1..($lines.Count - 1)] | ForEach-Object {
        $values = $_ -split ','
        $obj = [ordered]@{}
        for ($i = 0; $i -lt $headers.Count; $i++) {
            $val = if ($i -lt $values.Count) { $values[$i].Trim() } else { '' }
            $obj[$headers[$i]] = $val
        }
        [PSCustomObject]$obj
    }

    # Trim all values and normalize CHARACTERS to uppercase
    $data = $data | ForEach-Object {
        $row = $_
        $row.PSObject.Properties | ForEach-Object {
            if ($_.Value) { $_.Value = $_.Value.Trim() }
        }
        if ($row.CHARACTERS) { $row.CHARACTERS = $row.CHARACTERS.ToUpper() }
        $row
    }

    # Scale from the 7Y base reference to the requested tier.
    # Reference multiplier: 7Y = 1.00 (the CSV IS the base).
    # 7RS+5D = x4.00, 7RS+3D = x3.00, etc.
    $targetD = if ($Tier -match '^([0-5])[Dd]$') { [int]$Matches[1] } else { 5 }
    $ratio   = Get-StatMultiplier -RS 7 -Diamonds $targetD
    if ([math]::Abs($ratio - 1.0) -gt 0.001) {
        $scalable = @("HEALTH","DAMAGE","ARMOR","FOCUS","RESIST")
        $data = $data | ForEach-Object {
            $row   = $_
            $props = [ordered]@{}
            foreach ($p in $row.PSObject.Properties) {
                if ($p.Name -in $scalable) {
                    $raw = [double]($p.Value -replace ',','')
                    $props[$p.Name] = [string][math]::Round($raw * $ratio)
                } else {
                    $props[$p.Name] = $p.Value
                }
            }
            [PSCustomObject]$props
        }
    }

    # Apply GT21 gear set flat CC/CD bonuses (not captured in CSV export).
    # All competitive characters are GT21: +30 Crit Chance, +20 Crit Damage.
    $data = $data | ForEach-Object {
        $row = $_
        $cc = [double]($row.'CRIT CHANCE' -replace ',','')
        $cd = [double]($row.'CRIT DAMAGE' -replace ',','')
        $row.'CRIT CHANCE' = [string][math]::Round($cc + 30)
        $row.'CRIT DAMAGE' = [string][math]::Round($cd + 20)
        $row
    }

    return $data
}

function Find-Character {
    param(
        [string]$Query,
        [array]$Roster
    )
    $q = $Query.Trim().ToUpper()
    $exact = $Roster | Where-Object { $_.CHARACTERS -eq $q }
    if ($exact) { return $exact }
    $partial = $Roster | Where-Object { $_.CHARACTERS -like "*$q*" }
    return $partial
}

function Get-CharacterStats {
    param(
        [string]$Name,
        [string]$Tier = "5d"
    )
    $roster = Load-Tier -Tier $Tier
    $matches = Find-Character -Query $Name -Roster $roster
    if (-not $matches) {
        Write-Host "No character found matching '$Name'" -ForegroundColor Red
        return $null
    }
    if (@($matches).Count -gt 1) {
        Write-Host "Multiple matches for '$Name':" -ForegroundColor Yellow
        $matches | ForEach-Object { Write-Host "  - $($_.CHARACTERS)" -ForegroundColor Yellow }
        Write-Host "Please be more specific." -ForegroundColor Yellow
        return $null
    }
    return $matches
}

function Format-StatRow {
    param([object]$Char, [switch]$Compact)
    if ($Compact) {
        $iso = if ($Char._IsoClass) { "  [$($Char._IsoClass.ToUpper())]" } else { "" }
        "{0,-35} SPD:{1,3}  HP:{2,12}  DMG:{3,10}  CC:{4,3}  CD:{5,3}{6}" -f `
            $Char.CHARACTERS, $Char.SPEED, $Char.HEALTH, $Char.DAMAGE,
            $Char.'CRIT CHANCE', $Char.'CRIT DAMAGE', $iso
    } else {
        $Char
    }
}

$script:_statProg   = $null
$script:_isoClasses = $null

function Get-StatProgression {
    if ($script:_statProg) { return $script:_statProg }
    $path = Join-Path $PSScriptRoot "..\data\stat-progression.json"
    $script:_statProg = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
    return $script:_statProg
}

function Get-IsoClassData {
    # Returns the iso-classes.json entry for a given class name, or $null if not found.
    param([string]$ClassName)
    if (-not $script:_isoClasses) {
        $path = Join-Path $PSScriptRoot "..\data\iso-classes.json"
        $script:_isoClasses = (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json).classes
    }
    return @($script:_isoClasses | Where-Object { $_.class -ieq $ClassName })[0]
}

function Apply-IsoStats {
    # Applies ISO-8 stat bonuses to an already-tier-scaled character object.
    # HP/DMG/Armor/Focus/Resist: multiplicative (1 + pct/100).
    # CritChance/CritDamage: additive to CSV column value (e.g. +35 to a base of 45 = 80).
    param([object]$Char, [string]$IsoClass)
    if (-not $IsoClass) { return $Char }
    $isoData = Get-IsoClassData -ClassName $IsoClass
    if (-not $isoData) {
        Write-Host ("  WARNING: Unknown ISO class '{0}' — valid: Striker, Raider, Skirmisher, Fortifier, Healer" -f $IsoClass) -ForegroundColor Yellow
        return $Char
    }

    $b = $isoData.stat_bonuses
    $props = [ordered]@{}
    foreach ($p in $Char.PSObject.Properties) { $props[$p.Name] = $p.Value }

    # Multiplicative stat bonuses
    $multMap = @(
        @{ Prop = 'HEALTH'; Bonus = 'max_health_pct'  }
        @{ Prop = 'DAMAGE'; Bonus = 'damage_pct'       }
        @{ Prop = 'ARMOR';  Bonus = 'armor_pct'        }
        @{ Prop = 'FOCUS';  Bonus = 'focus_pct'        }
        @{ Prop = 'RESIST'; Bonus = 'resistance_pct'   }
    )
    foreach ($m in $multMap) {
        $bonusVal = $b.($m.Bonus)
        if ($bonusVal) {
            $raw = [double]($props[$m.Prop] -replace ',', '')
            $props[$m.Prop] = [string][math]::Round($raw * (1.0 + [double]$bonusVal / 100.0))
        }
    }

    # Additive crit stats (CSV values are raw numbers like 45, 170 — add flat amount)
    if ($b.crit_chance_pct) {
        $raw = [double]($props.'CRIT CHANCE' -replace ',', '')
        $props.'CRIT CHANCE' = [string][math]::Round($raw + [double]$b.crit_chance_pct)
    }
    if ($b.crit_damage_pct) {
        $raw = [double]($props.'CRIT DAMAGE' -replace ',', '')
        $props.'CRIT DAMAGE' = [string][math]::Round($raw + [double]$b.crit_damage_pct)
    }

    $result = [PSCustomObject]$props
    $result | Add-Member -NotePropertyName _IsoClass -NotePropertyValue $IsoClass -Force
    return $result
}

function Parse-CharTier {
    # Parses "Name[-tier][-IsoClass]" into { Name, RS, Diamonds, IsoClass }
    # Progression: Yellow (base) → Red Stars 1-7 → Diamonds 0-5
    # Diamonds are ONLY unlocked at 7R. RS < 7 always means 0 diamonds.
    # Tier tag formats (case-insensitive):
    #   Name-6R                → 6 red stars, 0 diamonds
    #   Name-7R                → 7 red stars, DefaultDiamonds
    #   Name-7R3D              → 7 red stars, 3 diamonds (fully explicit)
    #   Name-3D                → shorthand for 7R3D (diamonds imply 7R)
    #   Name                   → DefaultRS, DefaultDiamonds
    # ISO class suffix (appended after tier tag):
    #   Name-3D-Raider         → 3D tier, Raider ISO class
    #   Name-7R5D-Striker      → 7R5D tier, Striker ISO class
    #   Name-Skirmisher        → DefaultRS/DefaultDiamonds, Skirmisher ISO
    # Valid ISO classes: Striker, Raider, Skirmisher, Fortifier, Healer
    param([string]$Entry, [int]$DefaultRS = 7, [int]$DefaultDiamonds = 3)
    $trimmed = $Entry.Trim()

    # Strip ISO class suffix if present (must be one of the 5 known classes at end of string)
    $isoClass = $null
    $isoNorm  = @{ 'striker'='Striker'; 'raider'='Raider'; 'skirmisher'='Skirmisher'; 'fortifier'='Fortifier'; 'healer'='Healer' }
    if ($trimmed -imatch '^(.+)-(Striker|Raider|Skirmisher|Fortifier|Healer)$') {
        $isoClass = $isoNorm[$Matches[2].ToLower()]
        $trimmed  = $Matches[1].Trim()
    }

    # Combined RS + diamonds: Name-6R3D
    if ($trimmed -match '^(.+?)-([1-7])[Rr]([0-5])[Dd]$') {
        $rs = [int]$Matches[2]; $d = [int]$Matches[3]
        if ($rs -lt 7 -and $d -gt 0) {
            Write-Host ("  WARNING: '{0}' — Diamonds require 7R. Treating as {1}R0D." -f $Entry.Trim(), $rs) -ForegroundColor Yellow
            $d = 0
        }
        return [PSCustomObject]@{ Name = $Matches[1].Trim(); RS = $rs; Diamonds = $d; IsoClass = $isoClass }
    }
    # RS only: Name-6R
    if ($trimmed -match '^(.+?)-([1-7])[Rr]$') {
        $rs = [int]$Matches[2]
        $d  = if ($rs -eq 7) { $DefaultDiamonds } else { 0 }
        return [PSCustomObject]@{ Name = $Matches[1].Trim(); RS = $rs; Diamonds = $d; IsoClass = $isoClass }
    }
    # Diamonds only: Name-3D (implies 7R since diamonds require it)
    if ($trimmed -match '^(.+?)-([0-5])[Dd]$') {
        return [PSCustomObject]@{ Name = $Matches[1].Trim(); RS = 7; Diamonds = [int]$Matches[2]; IsoClass = $isoClass }
    }
    return [PSCustomObject]@{ Name = $trimmed; RS = $DefaultRS; Diamonds = $DefaultDiamonds; IsoClass = $isoClass }
}

function Get-StatMultiplier {
    # Returns the combined (1 + rs_bonus + diamond_bonus) multiplier for a given RS+D level.
    param([int]$RS, [int]$Diamonds)
    $prog = Get-StatProgression
    return 1.0 + [double]($prog.red_stars."$RS") + [double]($prog.diamonds."$Diamonds")
}

function Invoke-StatTier {
    # Rescales a character loaded via Load-Tier (which outputs at 7RS+5D = x4.00
    # equivalent) to the target RS+D. Always divide by 4.00 to undo Load-Tier's
    # scaling, then multiply by the target multiplier.
    # Speed, crit, block, dodge, accuracy are never touched.
    param([object]$Char, [int]$TargetRS, [int]$TargetDiamonds)
    $scalable = @("HEALTH","DAMAGE","ARMOR","FOCUS","RESIST")
    $ratio    = (Get-StatMultiplier -RS $TargetRS -Diamonds $TargetDiamonds) / 4.00

    $props = [ordered]@{}
    foreach ($p in $Char.PSObject.Properties) {
        if ($p.Name -in $scalable -and [math]::Abs($ratio - 1.0) -gt 0.001) {
            $raw = [double]($p.Value -replace ',','')
            $props[$p.Name] = [string][math]::Round($raw * $ratio)
        } else {
            $props[$p.Name] = $p.Value
        }
    }
    $result = [PSCustomObject]$props
    $result | Add-Member -NotePropertyName _Tier -NotePropertyValue "${TargetRS}R${TargetDiamonds}D" -Force
    return $result
}

function Resolve-CharacterList {
    # Resolves a list of "Name[-tag]" strings into scaled character objects.
    # Load-Tier() returns the 7Y CSV scaled to 5D-equivalent (x4.00).
    # Invoke-StatTier then rescales from that 5D reference to each character's target RS+D.
    # DefaultTier ("3d","4d","5d") sets the RS+D for untagged entries.
    param([string[]]$Entries, [string]$DefaultTier = "3d")

    $defD  = if ($DefaultTier -match '^([0-5])[Dd]$') { [int]$Matches[1] } else { 3 }
    $defRS = 7

    $refRoster = @(Load-Tier)    # 5D reference — no scaling
    $results   = [System.Collections.Generic.List[object]]::new()
    $notFound  = @()

    foreach ($entry in ($Entries | Where-Object { $_.Trim() -ne '' })) {
        $parsed = Parse-CharTier -Entry $entry -DefaultRS $defRS -DefaultDiamonds $defD
        $match  = @(Find-Character -Query $parsed.Name -Roster $refRoster)[0]
        if ($match) {
            $scaled = Invoke-StatTier -Char $match -TargetRS $parsed.RS -TargetDiamonds $parsed.Diamonds
            if ($parsed.IsoClass) {
                $scaled = Apply-IsoStats -Char $scaled -IsoClass $parsed.IsoClass
            }
            $results.Add($scaled)
        } else {
            $notFound += "'$($parsed.Name)' [$($parsed.RS)R$($parsed.Diamonds)D]"
        }
    }

    if ($notFound) {
        Write-Host ("  WARNING: Not found in CSV: " + ($notFound -join ', ')) -ForegroundColor Yellow
    }
    return @($results)
}

Export-ModuleMember -Function Load-Tier, Find-Character, Get-CharacterStats, Format-StatRow, `
    Parse-CharTier, Resolve-CharacterList, Get-StatProgression, Get-StatMultiplier, Invoke-StatTier, `
    Get-IsoClassData, Apply-IsoStats
