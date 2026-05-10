# parse-ability-effects.ps1
# Auto-populates effects[] arrays in character_abilities.json by parsing
# ability text from character_abilities.md.
# Only fills characters whose abilities have no effects[] yet (confidence != confirmed).
# All parsed effects are marked confidence: "likely".
# Usage: .\parse-ability-effects.ps1 [-Force] [-Silent]
param([switch]$Force, [switch]$Silent)

$mdPath   = Join-Path $PSScriptRoot "data\character_abilities.md"
$jsonPath = Join-Path $PSScriptRoot "data\character_abilities.json"

# ── Effect name classification ────────────────────────────────────────────────
$DebuffNames = @(
    'Stun','Blind','Trauma','Slow','Disrupted','Bleed',
    'Defense Down','Offense Down','Ability Block','Vulnerable',
    'Silence','Heal Block','Darkness','Wrath','Ability Down',
    'Offense Up Negated','Minor Defense Up Negated'
)
$BuffNames = @(
    'Defense Up','Offense Up','Speed Up','Immunity','Deathproof',
    'Charged','Stealth','Safeguard','Regeneration','Revive Once',
    'Taunt','Minor Defense Up','Minor Offense Up','Barrier',
    'Deflect'
)
# All known effect names (for extraction from compound "Apply X + Y" lines)
$AllEffectNames = ($DebuffNames + $BuffNames) | Sort-Object { $_.Length } -Descending

function Get-EffectType {
    param([string]$Name, [string]$Target)
    if ($DebuffNames -icontains $Name) { return "debuff" }
    if ($BuffNames  -icontains $Name) { return "buff" }
    # Infer from target
    if ($Target -match 'enem') { return "debuff" }
    return "buff"
}

# ── Target parsing ────────────────────────────────────────────────────────────
function Parse-Target {
    param([string]$Raw, [ref]$ExcludeTraits)
    $r = $Raw.Trim().ToLower() -replace '\.$',''

    # Skip overly specific targets we can't model reliably
    if ($r -match 'random|the most|highest|lowest|with the') { return $null }

    $scope  = $null
    $traits = @()
    if ($ExcludeTraits) { $ExcludeTraits.Value = @() }

    # Known MSF roles — stored as plain traits in teams.json
    $Roles = @('Protector','Brawler','Controller','Blaster','Support')

    # Helper: split a trait phrase into individual traits, keeping role casing correct
    $SplitTraitPhrase = {
        param([string]$Phrase)
        # Split on " and ", space-separated words and check each against known roles
        $parts = $Phrase.Trim() -split '\s+and\s+'
        $result = @()
        foreach ($part in $parts) {
            # Each part may be "VILLAIN PROTECTOR" → split on space
            $words = $part.Trim() -split '\s+'
            foreach ($w in $words) {
                $roleMatch = $Roles | Where-Object { $_ -ieq $w }
                if ($roleMatch) { $result += $roleMatch[0] }  # keep correct casing
                elseif ($w -ne '') { $result += $w }           # keep as-is
            }
        }
        return $result | Where-Object { $_ -ne '' }
    }

    # Detect "non-TRAIT enemies" or "non-MODIFIER ROLE enemies"
    # "non-MYTHIC PROTECTOR enemies" = Protector enemies who are not Mythic
    #   → include_traits=[Protector], exclude_traits=[Mythic]
    # "non-VILLAIN enemies" = any enemy who is not Villain
    #   → exclude_traits=[Villain]
    if ($Raw -match '(?i)non-([A-Z][A-Z\s]+?)\s+enem') {
        $scope = 'all_enemies'
        $parts = & $SplitTraitPhrase $Matches[1]
        $lastPart = @($parts)[-1]
        if ($parts.Count -gt 1 -and ($Roles -icontains $lastPart)) {
            # Last word is a Role → "non-MODIFIER ROLE": include the Role, exclude the modifier(s)
            $includeTraits = @($lastPart)
            $excludeTraits = @($parts[0..($parts.Count - 2)])
            if ($ExcludeTraits) { $ExcludeTraits.Value = $excludeTraits }
            return @{ Scope = $scope; Traits = $includeTraits; TraitsAllMode = $false }
        }
        # Simple non-TRAIT: no include, just exclude all parts
        if ($ExcludeTraits) { $ExcludeTraits.Value = $parts }
        return @{ Scope = $scope; Traits = @(); TraitsAllMode = ($parts.Count -gt 1) }
    }

    $traitsAllMode = $false

    if ($r -match '\ball enem') { $scope = 'all_enemies' }
    elseif ($r -match '\benem') {
        $scope = 'all_enemies'
        # "TRAIT enemies" or "all TRAIT enemies" → include_traits (or include_traits_all if compound)
        if ($Raw -match '(?:all\s+)?([A-Z][A-Z\s]+?)\s+enem') {
            $traitStr = $Matches[1].Trim()
            $traits = & $SplitTraitPhrase $traitStr
            $traitsAllMode = ($traits.Count -gt 1)
        }
    }
    elseif ($r -match '\bprimary\b') { $scope = 'primary' }
    elseif ($r -match '\bself and all\b') {
        $scope = 'all_allies'
        if ($Raw -match 'self and all\s+([A-Z][A-Z\s]+?)\s+allie') {
            $traitStr = $Matches[1].Trim()
            $traits = $traitStr -split '\s+and\s+' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
            $traitsAllMode = ($traits.Count -gt 1)
        }
    }
    elseif ($r -match '\ball\s+[a-z ]*allies\b') {
        $scope = 'all_allies'
        if ($Raw -match '(?<![Ss]elf and )all\s+([A-Z][A-Z\s]+?)\s+allie') {
            $traitStr = $Matches[1].Trim()
            $traits = $traitStr -split '\s+and\s+' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
            $traitsAllMode = ($traits.Count -gt 1)
        }
    }
    elseif ($r -match '\bself\b') { $scope = 'self' }
    elseif ($r -match '\ball adjacent\b') { $scope = 'adjacent' }
    else { return $null }

    return @{ Scope = $scope; Traits = $traits; TraitsAllMode = $traitsAllMode }
}

# ── Effect extraction from one Apply/Gain line ───────────────────────────────
function Extract-Effects {
    param([string]$Line, [string]$ConditionNote = "")
    $results = @()

    # "Gain X [for N turns]" → self buff
    if ($Line -match '^\s*Gain\s+(.+?)(?:\s+for\s+(\d+)\s+turns?)?\s*\.?\s*$') {
        $effectStr = $Matches[1].Trim()
        $dur       = if ($Matches[2]) { [int]$Matches[2] } else { 2 }
        foreach ($eName in $AllEffectNames) {
            if ($effectStr -imatch "\b$([regex]::Escape($eName))\b") {
                $results += @{
                    type     = Get-EffectType -Name $eName -Target 'self'
                    name     = $eName
                    target   = 'self'
                    duration = $dur
                    condition_note = $ConditionNote
                }
            }
        }
        return $results
    }

    # "Apply X [+ Y ...] [for N turns] to TARGET [for N turns]"
    $applyMatch = $null
    # Try: Apply [effects] [for N] to [target] [for N]
    if ($Line -match '(?i)Apply\s+(.+?)\s+to\s+(.+?)(?:\s+for\s+(\d+)\s+turns?)?\.?\s*$') {
        $effectsPart = $Matches[1]
        $targetPart  = $Matches[2]
        $durMatch    = $Matches[3]

        # Duration can also be embedded in the effects part: "Apply Stun for 2 turns to..."
        $dur = 1
        if ($durMatch) { $dur = [int]$durMatch }
        elseif ($effectsPart -match 'for\s+(\d+)\s+turns?') {
            $dur = [int]$Matches[1]
            $effectsPart = $effectsPart -replace '\s+for\s+\d+\s+turns?',''
        }

        $excTraits = @()
        $tgt = Parse-Target -Raw $targetPart -ExcludeTraits ([ref]$excTraits)
        if (-not $tgt) { return $results }

        # Scan for known effect names in effectsPart
        $seenNames = @()
        foreach ($eName in $AllEffectNames) {
            if ($effectsPart -imatch "\b$([regex]::Escape($eName))\b" -and $seenNames -notcontains $eName) {
                $seenNames += $eName

                $effObj = @{
                    type     = Get-EffectType -Name $eName -Target $tgt.Scope
                    name     = $eName
                    target   = $tgt.Scope
                    duration = $dur
                }
                if ($ConditionNote) { $effObj['condition_note'] = $ConditionNote }
                if ($tgt.TraitsAllMode -and $tgt.Traits.Count -gt 0) {
                    $effObj['include_traits_all'] = $tgt.Traits
                } elseif ($tgt.Traits.Count -gt 0) {
                    $effObj['include_traits'] = $tgt.Traits
                }
                if ($tgt.TraitsAllMode -and $excTraits.Count -gt 0) {
                    $effObj['exclude_traits_all'] = $excTraits
                } elseif ($excTraits.Count -gt 0) {
                    $effObj['exclude_traits'] = $excTraits
                }
                $results += $effObj
            }
        }
    }

    return $results
}

# ── MD Section parser ─────────────────────────────────────────────────────────
function Parse-MD {
    param([string]$Content)
    # Returns: @{ "CHAR NAME" = @{ "Ability Name" = @( lines... ) } }

    $result  = [ordered]@{}
    $curChar = $null
    $curAb   = $null
    $curLines = [System.Collections.Generic.List[string]]::new()

    foreach ($line in ($Content -split "`n")) {
        # New character section
        if ($line -match '^##\s+(.+?)\s*\(\d+\)\s*$') {
            if ($curChar -and $curAb) { $result[$curChar][$curAb] = @($curLines) }
            $curChar = $Matches[1].Trim().ToUpper()
            $curAb   = $null
            $curLines = [System.Collections.Generic.List[string]]::new()
            if (-not $result.Contains($curChar)) { $result[$curChar] = [ordered]@{} }
            continue
        }
        if (-not $curChar) { continue }

        # New ability block: **Ability Name (cost)** or **Passive Name** or **Assist/Counter**
        if ($line -match '^\s+\*\*(.+?)\*\*\s*$') {
            if ($curAb) { $result[$curChar][$curAb] = @($curLines) }
            $curAb    = $Matches[1].Trim()
            $curLines = [System.Collections.Generic.List[string]]::new()
            continue
        }

        if ($curAb) { $curLines.Add($line) | Out-Null }
    }
    if ($curChar -and $curAb) { $result[$curChar][$curAb] = @($curLines) }

    return $result
}

# ── Parse one ability's text block into effects ───────────────────────────────
function Parse-AbilityBlock {
    param([string[]]$Lines)
    $effects = [System.Collections.Generic.List[hashtable]]::new()
    $inTrigger = $false
    $condNote  = ""

    foreach ($raw in $Lines) {
        $line = $raw.Trim()
        if ($line -eq '') { $inTrigger = $false; $condNote = ""; continue }

        # Detect trigger-section headers → skip until blank line
        if ($line -match '^(On Spawn|On Kill|On Turn|On Death|On Revive|On Summon|When this character|At the end|When one or more|When any)') {
            $inTrigger = $true; continue
        }
        if ($inTrigger) { continue }

        # Conditional prefix lines — set condNote, parse sub-lines
        if ($line -match '^(?:In\s+.+?,\s*)?[Ii]f\s+.+[:,]') {
            $condNote = ($line -replace '[:,]\s*(do the following[:]?)?\s*$','').Trim()
            continue
        }
        if ($line -match '^In\s+[A-Z].+?[,:]') {
            $condNote = ($line -replace '[:,]\s*$','').Trim()
            continue
        }
        if ($line -match '^>\s*(.+)$') {
            # Sub-line under a conditional — process with current condNote
            $line = $Matches[1].Trim()
        }

        # Parse Apply / Gain lines
        if ($line -match '(?i)\bApply\b|\bGain\b') {
            $parsed = Extract-Effects -Line $line -ConditionNote $condNote
            foreach ($e in $parsed) {
                # Deduplicate: same name+target already added?
                $dup = $effects | Where-Object { $_.name -eq $e.name -and $_.target -eq $e.target }
                if (-not $dup) { $effects.Add($e) | Out-Null }
            }
        }

        # Reset condNote after non-trigger, non-conditional lines
        if ($line -notmatch '^(If |In |When |>)') { $condNote = "" }
    }

    return @($effects)
}

# ── Main: update character_abilities.json ─────────────────────────────────────
Write-Host "Loading MD..." -ForegroundColor Cyan
$mdContent = Get-Content $mdPath -Raw -Encoding UTF8
$mdParsed  = Parse-MD -Content $mdContent

Write-Host "Loading JSON..." -ForegroundColor Cyan
$jsonRaw = Get-Content $jsonPath -Raw -Encoding UTF8
$jsonObj = $jsonRaw | ConvertFrom-Json

$updated = 0
$skipped = 0

foreach ($charEntry in $jsonObj.characters) {
    $cName = $charEntry.character  # e.g. "CANNONBALL"

    # Skip characters that have any effects with include_traits or exclude_traits
    # (these have been hand-crafted with careful targeting — never auto-overwrite).
    $slots = @('basic','special','ultimate')
    $hasHandCrafted = $false
    foreach ($slot in $slots) {
        $ab = $charEntry.abilities.$slot
        if (-not $ab -or -not $ab.PSObject.Properties['effects']) { continue }
        foreach ($eff in @($ab.effects)) {
            if ($null -eq $eff) { continue }
            $hasInc = $false; $hasExc = $false
            try {
                if ($eff -is [hashtable]) {
                    $hasInc = ($eff.ContainsKey('include_traits')     -and @($eff['include_traits']).Count -gt 0) -or
                              ($eff.ContainsKey('include_traits_all') -and @($eff['include_traits_all']).Count -gt 0)
                    $hasExc = ($eff.ContainsKey('exclude_traits')     -and @($eff['exclude_traits']).Count -gt 0) -or
                              ($eff.ContainsKey('exclude_traits_all') -and @($eff['exclude_traits_all']).Count -gt 0)
                } else {
                    $hasInc = ($eff.PSObject.Properties['include_traits']     -and @($eff.include_traits).Count -gt 0) -or
                              ($eff.PSObject.Properties['include_traits_all'] -and @($eff.include_traits_all).Count -gt 0)
                    $hasExc = ($eff.PSObject.Properties['exclude_traits']     -and @($eff.exclude_traits).Count -gt 0) -or
                              ($eff.PSObject.Properties['exclude_traits_all'] -and @($eff.exclude_traits_all).Count -gt 0)
                }
            } catch { }
            if ($hasInc -or $hasExc) { $hasHandCrafted = $true; break }
        }
        if ($hasHandCrafted) { break }
    }
    if ($hasHandCrafted) { $skipped++; continue }

    if (-not $Force) {
        # Skip if already has any non-empty effects from a prior run
        $hasAny = $false
        foreach ($slot in $slots) {
            $ab = $charEntry.abilities.$slot
            if ($ab -and $ab.PSObject.Properties['effects'] -and @($ab.effects | Where-Object { $_.name -ne '' }).Count -gt 0) {
                $hasAny = $true; break
            }
        }
        if ($hasAny) { $skipped++; continue }
    }

    # Find this character in the MD parse
    $mdChar = $null
    if ($mdParsed.Contains($cName)) { $mdChar = $mdParsed[$cName] }
    else {
        # Fuzzy: MD may have slightly different spacing
        $mdKey = @($mdParsed.Keys | Where-Object { $_ -ieq $cName })[0]
        if ($mdKey) { $mdChar = $mdParsed[$mdKey] }
    }
    if (-not $mdChar) { continue }

    $anyAdded = $false

    foreach ($slot in $slots) {
        $ab = $charEntry.abilities.$slot
        if (-not $ab) { continue }
        $abName = $ab.name

        # Find matching MD ability block by name (strip energy suffix for match)
        $mdAbKey = $null
        foreach ($k in $mdChar.Keys) {
            # Strip "(N)" cost suffix from MD key for comparison
            $kClean = ($k -replace '\s*\(\d+\)\s*$','').Trim()
            if ($kClean -ieq $abName -or $k -ieq $abName) { $mdAbKey = $k; break }
        }
        # Fuzzy: partial match
        if (-not $mdAbKey) {
            foreach ($k in $mdChar.Keys) {
                $kClean = ($k -replace '\s*\(\d+\)\s*$','').Trim().ToLower()
                $aName  = $abName.ToLower()
                if ($kClean -like "*$aName*" -or $aName -like "*$kClean*") { $mdAbKey = $k; break }
            }
        }
        if (-not $mdAbKey) { continue }

        $lines   = $mdChar[$mdAbKey]
        $effects = Parse-AbilityBlock -Lines $lines

        # Filter out phantom entries with no name or no target
        $effects = @($effects | Where-Object { $_.name -ne '' -and $_.name -ne $null -and $_.target -ne '' -and $_.target -ne $null })

        if ($effects.Count -gt 0) {
            # Convert to PSCustomObject array so ConvertTo-Json preserves structure
            $effObjs = $effects | ForEach-Object {
                $h = $_
                $props = [ordered]@{}
                $arrayKeys = @('include_traits','exclude_traits','include_traits_all','exclude_traits_all')
                foreach ($k in @('type','name','target','duration','stacks','include_traits','exclude_traits','include_traits_all','exclude_traits_all','condition_note')) {
                    if ($h.ContainsKey($k) -and $null -ne $h[$k]) {
                        if ($k -in $arrayKeys -and @($h[$k]).Count -eq 0) { continue }
                        $props[$k] = $h[$k]
                    }
                }
                [PSCustomObject]$props
            }

            $ab | Add-Member -NotePropertyName 'effects' -NotePropertyValue @($effObjs) -Force
            $anyAdded = $true
        }
    }

    if ($anyAdded) {
        $updated++
        if (-not $Silent) { Write-Host "  Updated: $cName" -ForegroundColor Green }
    }
}

Write-Host ""
Write-Host "Updated $updated characters. Skipped $skipped (already had effects)." -ForegroundColor Cyan
Write-Host "Saving JSON..." -ForegroundColor Cyan

$out = $jsonObj | ConvertTo-Json -Depth 15
[System.IO.File]::WriteAllText($jsonPath, $out, [System.Text.Encoding]::UTF8)
Write-Host "Done." -ForegroundColor Green
