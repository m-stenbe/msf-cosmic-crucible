# Api.psm1 -- Official MSF API integration (requires MSF_API_KEY)

function Invoke-MsfApi {
    param([string]$Endpoint)
    if (-not $env:MSF_API_KEY) {
        Write-Host "MSF_API_KEY not set. Ability/skill data unavailable." -ForegroundColor Yellow
        return $null
    }
    $headers = @{ "Authorization" = "Bearer $env:MSF_API_KEY" }
    try {
        Invoke-RestMethod -Uri "https://hub.marvelstrikeforce.com/$Endpoint" -Headers $headers -TimeoutSec 10
    } catch {
        Write-Host "MSF API error: $_" -ForegroundColor Red
        return $null
    }
}

function Get-CharacterAbilities {
    param([string]$Slug)
    if (-not $env:MSF_API_KEY) {
        Write-Host "MSF_API_KEY not set -- ability data unavailable." -ForegroundColor Yellow
        return $null
    }
    Invoke-MsfApi -Endpoint "en/characters/$Slug"
}

Export-ModuleMember -Function Invoke-MsfApi, Get-CharacterAbilities
