# Kiem tra hang hoabanfood.com -> ghi site/status.json
# Chay tren GitHub Actions (pwsh) va ca Windows PowerShell 5.1 de thu.
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = $PSScriptRoot
$siteDir = Join-Path $root 'site'
New-Item -ItemType Directory -Force $siteDir | Out-Null

function Get-Html($url) {
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 40 `
        -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) ThongBaoHang/1.0'
    return [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
}
function Dec($s) { [System.Net.WebUtility]::HtmlDecode($s) }

# ---- trang thai lan truoc (lay tu trang web da dang) ----
$prevIn = @{}
if ($env:PREV_URL) {
    try {
        $prev = Invoke-RestMethod -Uri ($env:PREV_URL + '?t=' + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) -TimeoutSec 20
        foreach ($p in $prev.products) {
            $prevIn[$p.url] = @($p.variants | Where-Object { $_.inStock } | ForEach-Object { $_.key })
        }
        Write-Host "Da doc trang thai cu: $($prev.checkedAt)"
    } catch { Write-Host "Chua co trang thai cu ($($_.Exception.Message))" }
}

$urls = Get-Content (Join-Path $root 'urls.txt') -Encoding UTF8 |
    ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Unique

$products = @()
$news = @()
foreach ($url in $urls) {
    $slug = ($url.TrimEnd('/') -split '/')[-1]
    $p = [ordered]@{ url = $url; slug = $slug; title = $slug; image = $null; inStock = $false; variants = @(); error = $null }
    try {
        $html = Get-Html $url
        $m = [regex]::Match($html, '<h1[^>]*>\s*([^<]+?)\s*</h1>')
        if ($m.Success) { $p.title = Dec $m.Groups[1].Value }
        $m = [regex]::Match($html, '<img[^>]*class="[^"]*wp-post-image[^"]*"[^>]*>')
        if ($m.Success) {
            $im = [regex]::Match($m.Value, '\ssrc="(https?://[^"]+)"')
            if ($im.Success) { $p.image = Dec $im.Groups[1].Value }
        }

        # ten hien thi cua tung loai: <option value="500gram">500gram</option>
        $labels = @{}
        foreach ($o in [regex]::Matches($html, '<option value="([^"]+)"[^>]*>([^<]+)</option>')) {
            $labels[$o.Groups[1].Value] = (Dec $o.Groups[2].Value).Trim()
        }

        $m = [regex]::Match($html, 'data-product_variations="([^"]*)"')
        if ($m.Success) {
            $vars = (Dec $m.Groups[1].Value) | ConvertFrom-Json
            foreach ($v in @($vars)) {
                if ($v -is [bool]) { continue }
                $vals = @($v.attributes.PSObject.Properties | ForEach-Object { [string]$_.Value })
                $key = $vals -join '|'
                $name = ($vals | ForEach-Object { if ($labels.ContainsKey($_)) { $labels[$_] } else { $_ } }) -join ' '
                $p.variants += [ordered]@{ key = $key; name = $name; price = [double]$v.display_price; inStock = [bool]$v.is_in_stock }
            }
        } elseif ($html -match 'class="[^"]*single_add_to_cart_button') {
            $pm = [regex]::Match($html, '<meta property="product:price:amount" content="([\d.]+)"')
            $price = if ($pm.Success) { [double]$pm.Groups[1].Value } else { 0 }
            $p.variants += [ordered]@{ key = 'main'; name = 'Mặc định'; price = $price; inStock = -not ($html -match 'class="stock out-of-stock"') }
        } else {
            $p.variants += [ordered]@{ key = 'main'; name = 'Mặc định'; price = 0; inStock = $false }
        }
    } catch {
        $p.error = $_.Exception.Message
    }

    $inNow = @($p.variants | Where-Object { $_.inStock })
    $p.inStock = $inNow.Count -gt 0
    $before = if ($prevIn.ContainsKey($url)) { $prevIn[$url] } else { @() }
    $fresh = @($inNow | Where-Object { $before -notcontains $_.key })
    if ($fresh.Count -gt 0) {
        $news += "$($p.title): " + (($fresh | ForEach-Object { $_.name }) -join ', ')
    }
    $state = if ($p.error) { 'LOI: ' + $p.error } else { ($p.variants | ForEach-Object { "$($_.name)=$(if ($_.inStock) {'CO'} else {'het'})" }) -join ' | ' }
    Write-Host "[$slug] $state"
    $products += $p
}

$out = [ordered]@{
    checkedAt    = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    products     = $products
    newlyInStock = $news
}
$json = $out | ConvertTo-Json -Depth 6
[IO.File]::WriteAllText((Join-Path $siteDir 'status.json'), $json, (New-Object Text.UTF8Encoding $false))

if ($env:GITHUB_OUTPUT) {
    $msg = ($news -join ' ; ') -replace "[\r\n]", ' '
    Add-Content -Path $env:GITHUB_OUTPUT -Value "new=$(if ($news.Count) {'1'} else {'0'})"
    Add-Content -Path $env:GITHUB_OUTPUT -Value "msg=$msg"
}
if ($news.Count) { Write-Host "CO HANG MOI: $($news -join ' ; ')" }
