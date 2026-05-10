# PalApi.psm1 -- MSF PAL community API (traits, no key needed)

function Get-PalCharacters {
    $cachePath = Join-Path $PSScriptRoot "..\cache\pal-characters.json"
    if (Test-Path $cachePath) {
        try { return (Get-Content $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { Write-Host "Cache read failed, re-fetching..." -ForegroundColor Yellow }
    }
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $data = Invoke-RestMethod -Uri "https://msf.pal.gg/rest/v1/characters" -TimeoutSec 10
        $cacheDir = Split-Path $cachePath
        if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
        $data | ConvertTo-Json -Depth 5 | Set-Content $cachePath -Encoding UTF8
        return $data
    } catch {
        Write-Host "WARNING: Could not fetch PAL character data. Trait filtering unavailable." -ForegroundColor Yellow
        return @()
    }
}

function Get-PalTraits {
    $cachePath = Join-Path $PSScriptRoot "..\cache\pal-traits.json"
    if (Test-Path $cachePath) {
        try { return (Get-Content $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { }
    }
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $data = Invoke-RestMethod -Uri "https://msf.pal.gg/rest/v1/traits" -TimeoutSec 10
        $cacheDir = Split-Path $cachePath
        if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
        $data | ConvertTo-Json -Depth 5 | Set-Content $cachePath -Encoding UTF8
        return $data
    } catch {
        Write-Host "WARNING: Could not fetch PAL trait data." -ForegroundColor Yellow
        return @()
    }
}

function ConvertTo-PalSlug {
    # Convert CSV name (ALL CAPS) to a PAL API id format (lowercase-hyphenated)
    param([string]$CsvName)
    $slugMap = $null
    $slugMapPath = Join-Path $PSScriptRoot "..\data\name-slug-map.json"
    if (Test-Path $slugMapPath) {
        $slugMap = Get-Content $slugMapPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    # Check explicit map first (stored as PascalCase API slugs; PAL uses hyphen-lowercase)
    # PAL ids appear to be lowercase-hyphenated, e.g. "doctor-strange"
    $clean = $CsvName -replace '\(.*?\)', '' -replace '[^a-zA-Z0-9 ]', ''
    $clean = $clean.Trim()
    $slug = ($clean.ToLower().Split(' ') | Where-Object { $_ -ne '' }) -join '-'
    return $slug
}

function Get-CharacterTraits {
    param(
        [string]$CsvName,
        [array]$PalChars
    )
    if (-not $PalChars -or $PalChars.Count -eq 0) { return @() }
    $slug = ConvertTo-PalSlug -CsvName $CsvName
    $match = $PalChars | Where-Object { $_.id -eq $slug }
    if (-not $match) {
        # Fuzzy: try removing common suffixes
        $slugBase = $slug -replace '-zombie$', '' -replace '-mcu$', '' -replace '-classic$', ''
        $match = $PalChars | Where-Object { $_.id -eq $slugBase }
    }
    if ($match -and $match.traits) { return @($match.traits) }
    return @()
}

function Get-LocalTraits {
    # Load traits from data/teams.json (sourced from MSF2CSV char_info.py / official API)
    # teams.json format: { "Display Name": { "id": "PascalCase", "traits": [...] } }
    # CSV names are ALL CAPS; teams.json uses Title Case — requires case-insensitive lookup
    param([string]$CsvName)
    $teamsPath = Join-Path $PSScriptRoot "..\data\teams.json"
    if (-not (Test-Path $teamsPath)) { return @() }
    try {
        $teams = Get-Content $teamsPath -Raw -Encoding UTF8 | ConvertFrom-Json

        # Helper: given a display-name key, return the traits array
        $getTraits = {
            param($key)
            $entry = $teams.PSObject.Properties[$key]
            if ($entry -and $entry.Value.traits) { return @($entry.Value.traits) }
            return $null
        }

        # 1. Title-case the CSV name: "NIGHT THRASHER" -> "Night Thrasher"
        $ti = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo
        $titleName = $ti.ToTitleCase($CsvName.ToLower())
        $result = & $getTraits $titleName
        if ($result) { return $result }

        # 2. Strip suffix variant: "BLACK PANTHER (SHURI)" -> "Black Panther (Shuri)"
        $base = ($titleName -replace '\s*\(.*?\)\s*$', '').Trim()
        if ($base -ne $titleName) {
            $result = & $getTraits $base
            if ($result) { return $result }
        }

        # 3. Match by id field using name-slug-map (handles punctuation edge cases)
        $slugMapPath = Join-Path $PSScriptRoot "..\data\name-slug-map.json"
        if (Test-Path $slugMapPath) {
            $slugMap = Get-Content $slugMapPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $idProp = $slugMap.PSObject.Properties[$CsvName]
            if ($idProp) {
                $targetId = $idProp.Value
                $byId = $teams.PSObject.Properties | Where-Object { $_.Value.id -eq $targetId } | Select-Object -First 1
                if ($byId -and $byId.Value.traits) { return @($byId.Value.traits) }
            }
        }

        # 4. Case-insensitive fallback scan
        $csvLower = $CsvName.ToLower()
        $match = $teams.PSObject.Properties | Where-Object { $_.Name.ToLower() -eq $csvLower } | Select-Object -First 1
        if ($match -and $match.Value.traits) { return @($match.Value.traits) }

        return @()
    } catch {
        return @()
    }
}

function Build-TraitIndex {
    # Returns hashtable: CsvName -> @(trait1, trait2, ...)
    # Primary: data/teams.json (361 characters, sourced from MSF2CSV / official API)
    # PAL API kept as optional supplement but is currently unreachable
    param([array]$CsvRoster, [array]$PalChars)
    $index = @{}
    foreach ($char in $CsvRoster) {
        $name   = $char.CHARACTERS
        $traits = Get-LocalTraits -CsvName $name
        # Supplement with PAL data only if local returned nothing and PAL is available
        if ((-not $traits -or $traits.Count -eq 0) -and $PalChars -and $PalChars.Count -gt 0) {
            $traits = Get-CharacterTraits -CsvName $name -PalChars $PalChars
        }
        $index[$name] = $traits
    }
    return $index
}

Export-ModuleMember -Function Get-PalCharacters, Get-PalTraits, Get-CharacterTraits, Build-TraitIndex, ConvertTo-PalSlug, Get-LocalTraits
