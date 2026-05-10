# patch-teams-traits.ps1 — Add/update trait entries for new characters in teams.json

$teamsPath = 'data/teams.json'
$teams = Get-Content $teamsPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Set-CharTraits {
    param([object]$Teams, [string]$DisplayName, [string]$Id, [string[]]$Traits)
    $existing = $Teams.PSObject.Properties[$DisplayName]
    if ($existing) {
        $existing.Value.traits = $Traits
        Write-Host ("  Updated: " + $DisplayName) -ForegroundColor Green
    } else {
        $entry = [PSCustomObject]@{ id = $Id; traits = $Traits }
        $Teams | Add-Member -NotePropertyName $DisplayName -NotePropertyValue $entry -Force
        Write-Host ("  Added: " + $DisplayName) -ForegroundColor Cyan
    }
}

# New characters missing entirely
Set-CharTraits $teams 'Executioner'         'Executioner'        @('Villain','Cosmic','Skill','Brawler','Asgardian','Shadow Conclave')
Set-CharTraits $teams 'High Evolutionary'   'HighEvolutionary'   @('Villain','Cosmic','Tech','Support','Shadow Conclave')
Set-CharTraits $teams 'Malekith'            'Malekith'           @('Villain','Cosmic','Bio','Controller','Shadow Conclave')
Set-CharTraits $teams 'Thanos (Empowered)'  'ThanosEmpowered'    @('Villain','Cosmic','Mystic','Protector','Black Order','Shadow Conclave','Best Villain Buddies')

# Existing entries with missing traits
Set-CharTraits $teams 'Thanos'              'Thanos'             @('Villain','Cosmic','Mystic','Protector','Black Order','Shadow Conclave','Best Villain Buddies')
Set-CharTraits $teams 'Sylvie'             'Sylvie'             @('Villain','Cosmic','Mystic','Controller','Bifrost','Asgardian','Shadow Conclave')

$out = $teams | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText((Resolve-Path $teamsPath).Path, $out, [System.Text.Encoding]::UTF8)
Write-Host "`nDone." -ForegroundColor Green
