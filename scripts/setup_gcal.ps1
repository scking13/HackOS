# HackOS Gmail / Google Calendar Setup Wizard
# Creates gitignored gcal_local.cfg so build.ps1 can seed your Calendar app automatically.

$ErrorActionPreference = "Stop"
$RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$CfgPath = Join-Path $RootDir "gcal_local.cfg"
$GsPath  = Join-Path $RootDir "scripts\hackos_gcal_bridge.gs"

# Detect local Windows timezone offset in whole hours
$tzOffset = [int][Math]::Round((Get-Date).ToUniversalTime().Subtract((Get-Date)).TotalHours * -1)
Write-Host ""
Write-Host "=== HackOS Gmail / Google Calendar Setup ===" -ForegroundColor Cyan
Write-Host "Detected local timezone: UTC$(if ($tzOffset -ge 0) { "+$tzOffset" } else { "$tzOffset" })"
Write-Host ""
Write-Host "Choose connection mode:"
Write-Host "  1) Apps Script 2-Way Bridge (RECOMMENDED - zero Google Cloud setup, full Read/Write)"
Write-Host "  2) Direct Google Calendar API v3 (OAuth 2.0 - full Read/Write)"
Write-Host "  3) Secret / Public iCal (.ics) Feed (Read-only - fastest test)"
$choice = Read-Host "Enter 1, 2, or 3"

$lines = @()
switch ($choice) {
    "1" {
        $token = -join ((48..57 + 65..90 + 97..122) | Get-Random -Count 20 | ForEach-Object { [char]$_ })
        if (Test-Path $GsPath) {
            $gs = Get-Content $GsPath -Raw
            $gsReady = $gs -replace 'CHANGE_ME_TO_A_RANDOM_SECRET', $token
            Set-Clipboard -Value $gsReady
            Write-Host ""
            Write-Host "Copied hackos_gcal_bridge.gs (with generated secret token) to your clipboard!" -ForegroundColor Green
        }
        Write-Host "1. Open https://script.google.com -> New project -> paste -> Deploy -> Web app"
        Write-Host "2. Execute as: Me  |  Who has access: Anyone"
        $url = Read-Host "Paste your Web App URL (https://script.google.com/macros/s/.../exec)"
        $url = $url.Trim()
        Write-Host "Testing bridge connection..." -ForegroundColor Cyan
        $today = (Get-Date).ToString("yyyy-MM-dd")
        $resp = Invoke-RestMethod -Uri "$url`?token=$token&action=list&start=$today&end=$today" -Method Get
        Write-Host "Success! Bridge responded ok=$($resp.ok), events today=$($resp.items.Count)" -ForegroundColor Green
        $lines = @(
            "MODE=1",
            "TZ=$tzOffset",
            "URL=$url",
            "TOKEN=$token"
        )
    }
    "2" {
        $cid  = (Read-Host "Paste OAuth 2.0 Client ID (Desktop app)").Trim()
        $csec = (Read-Host "Paste OAuth 2.0 Client Secret").Trim()
        $redirect = "http://127.0.0.1:8765/callback"
        $scope = [System.Uri]::EscapeDataString("https://www.googleapis.com/auth/calendar.events")
        $authUrl = "https://accounts.google.com/o/oauth2/v2/auth?client_id=$cid&redirect_uri=$([System.Uri]::EscapeDataString($redirect))&response_type=code&scope=$scope&access_type=offline&prompt=consent"

        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://127.0.0.1:8765/")
        $listener.Start()
        Start-Process $authUrl
        Write-Host "Waiting for Google sign-in in your browser..." -ForegroundColor Cyan
        $ctx = $listener.GetContext()
        $code = $ctx.Request.QueryString["code"]
        $html = "<html><body><h2>HackOS Calendar Connected!</h2><p>You may close this tab.</p></body></html>"
        $buf = [System.Text.Encoding]::UTF8.GetBytes($html)
        $ctx.Response.ContentLength64 = $buf.Length
        $ctx.Response.OutputStream.Write($buf, 0, $buf.Length)
        $ctx.Response.Close()
        $listener.Stop()

        if (-not $code) { throw "Did not receive authorization code." }
        $tok = Invoke-RestMethod -Uri "https://oauth2.googleapis.com/token" -Method Post -Body @{
            client_id     = $cid
            client_secret = $csec
            code          = $code
            grant_type    = "authorization_code"
            redirect_uri  = $redirect
        }
        if (-not $tok.refresh_token) { throw "Google did not return a refresh_token." }
        Write-Host "Success! Received refresh token." -ForegroundColor Green
        $lines = @(
            "MODE=2",
            "TZ=$tzOffset",
            "CALID=primary",
            "CID=$cid",
            "CSEC=$csec",
            "RTOK=$($tok.refresh_token)"
        )
    }
    "3" {
        $url = (Read-Host "Paste your Secret/Public iCal (.ics) URL").Trim()
        Write-Host "Testing iCal feed..." -ForegroundColor Cyan
        $ics = Invoke-WebRequest -Uri $url -UseBasicParsing
        $cnt = ([regex]::Matches($ics.Content, "BEGIN:VEVENT")).Count
        Write-Host "Success! Downloaded $($ics.Content.Length) bytes ($cnt VEVENT entries)." -ForegroundColor Green
        $lines = @(
            "MODE=3",
            "TZ=$tzOffset",
            "URL=$url"
        )
    }
    default {
        throw "Invalid choice '$choice'."
    }
}

[System.IO.File]::WriteAllLines($CfgPath, $lines)
Write-Host ""
Write-Host "Saved $CfgPath (gitignored - never committed)." -ForegroundColor Green
$runBuild = Read-Host "Rebuild HackOS now with this config? (y/N)"
if ($runBuild -match '^[Yy]') {
    & (Join-Path $RootDir "build.ps1")
}
