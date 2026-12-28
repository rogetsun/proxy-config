#requires -Version 5.1
<#
  按桌面 mihomo.yaml 分流逻辑配置 Bowel 默认路由组与 GEOSITE/GEOIP 规则
  - 复用 Bowel 自带 24h 自动更新的 GeoSite.dat / GeoIP.dat
  - 所有业务分组统一跟随默认出口（default）
  - 支持重复运行（幂等），不含任何订阅或节点敏感信息
#>

$ErrorActionPreference = "Stop"

# 解析 bowel.exe 路径
$bowelCmd = Get-Command bowel -ErrorAction SilentlyContinue
if ($bowelCmd) {
    $bowel = $bowelCmd.Source
} else {
    $bowel = Join-Path $env:LOCALAPPDATA "Programs\bowel\bowel.exe"
}
if (-not (Test-Path $bowel)) {
    throw "未找到 bowel.exe：$bowel"
}

# Windows 下 bowel.exe 为 GUI 子系统程序，管道捕获（| Out-String）可确保 PowerShell 5.1 同步等待其退出并取得退出码
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

function Invoke-Bowel {
    param([string[]]$ArgsList)
    $output = (& $bowel @ArgsList 2>&1 | Out-String)
    $code = $LASTEXITCODE
    if ($output.Trim()) {
        Write-Host $output.TrimEnd()
    }
    if ($code -ne 0) {
        throw "bowel 命令失败（退出码 $code）：bowel $($ArgsList -join ' ')"
    }
}

# 1. 新建缺失的路由组
$routesRaw = (& $bowel routes --json 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) {
    throw "无法读取 Bowel 当前路由组，请确认 Bowel 正在运行。输出：$routesRaw"
}
$existingRoutes = ($routesRaw | ConvertFrom-Json).routes
$existingNames = @($existingRoutes | ForEach-Object { $_.id }) + @($existingRoutes | ForEach-Object { $_.name })

$newGroups = @("Google", "Telegram", "微软服务", "苹果服务")
foreach ($g in $newGroups) {
    if ($existingNames -notcontains $g) {
        Write-Host "[新建分组] $g"
        Invoke-Bowel @("route", "new", $g)
    } else {
        Write-Host "[已存在] 分组 $g"
    }
}

# 2. 按优先级从上到下调整 10 个路由组顺序（default 固定垫底）
Write-Host "[调整顺序] 按 mihomo 优先级排列分组..."
Invoke-Bowel @("route", "move", "reject", "--at", "1")
Invoke-Bowel @("route", "move", "Google", "--before", "ai")
Invoke-Bowel @("route", "move", "Telegram", "--after", "Google")
Invoke-Bowel @("route", "move", "media", "--after", "ai")
Invoke-Bowel @("route", "move", "dev", "--after", "media")
Invoke-Bowel @("route", "move", "微软服务", "--after", "dev")
Invoke-Bowel @("route", "move", "苹果服务", "--after", "微软服务")
Invoke-Bowel @("route", "move", "direct", "--after", "苹果服务")

# 3. 补齐 GEOSITE / GEOIP 规则（先检查现有规则避免重复）
$rulesJsonRaw = (& $bowel rules list --json 2>&1 | Out-String)
$existingRuleKeys = @{}
if ($LASTEXITCODE -eq 0 -and $rulesJsonRaw) {
    $parsedRules = $rulesJsonRaw | ConvertFrom-Json
    $ruleItems = if ($parsedRules.rules) { $parsedRules.rules } else { $parsedRules }
    foreach ($item in $ruleItems) {
        if ($item.pattern -and $item.route) {
            $existingRuleKeys["$($item.pattern.ToLowerInvariant())|$($item.route)"] = $true
        } elseif ($item.target -and $item.route) {
            $existingRuleKeys["$($item.target.ToLowerInvariant())|$($item.route)"] = $true
        } elseif ($item.value -and $item.route) {
            $existingRuleKeys["$($item.value.ToLowerInvariant())|$($item.route)"] = $true
        }
    }
}

$desiredRules = @(
    @{ Target = "geosite:category-ads-all"; Route = "reject" },
    @{ Target = "geosite:google-gemini";    Route = "Google" },
    @{ Target = "geosite:youtube";          Route = "Google" },
    @{ Target = "geosite:google";           Route = "Google" },
    @{ Target = "geosite:category-ai-!cn";  Route = "ai" },
    # media 内置已包含 geo:youtube / geo:netflix 等流媒体服务，无需重复添加
    @{ Target = "geosite:github";           Route = "dev" },
    @{ Target = "geosite:telegram";         Route = "Telegram" },
    @{ Target = "geoip:telegram";           Route = "Telegram" }, # 默认 no-resolve
    @{ Target = "geosite:microsoft";        Route = "微软服务" },
    @{ Target = "geosite:apple";            Route = "苹果服务" }
)

foreach ($r in $desiredRules) {
    $key = "$($r.Target.ToLowerInvariant())|$($r.Route)"
    if ($existingRuleKeys.ContainsKey($key)) {
        Write-Host "[已存在] $($r.Target) -> $($r.Route)"
        continue
    }
    Write-Host "[添加规则] $($r.Target) -> $($r.Route)"
    Invoke-Bowel @("rules", "add", $r.Target, $r.Route)
}

# 4. 设置出口策略：所有业务分组统一跟随默认出口
$followGroups = @("Google", "Telegram", "ai", "media", "dev", "微软服务", "苹果服务")
foreach ($g in $followGroups) {
    Write-Host "[跟随默认出口] $g"
    Invoke-Bowel @("route", "follow", $g, "on")
}

# 5. 切换到规则模式
Write-Host "[切换模式] rule"
Invoke-Bowel @("mode", "rule")

Write-Host "配置完成。"
