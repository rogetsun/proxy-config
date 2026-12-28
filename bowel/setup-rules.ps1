#requires -Version 5.1
<#
  按交互菜单配置 Bowel 路由组与规则（Windows）
  1. 基础分组与分流规则（复用 Bowel 自带 24h 自动更新的 GeoSite.dat / GeoIP.dat）
  2. 本机端口与进程分流分组（按 clash/cover-rule.js 导入本机 SOCKS5 节点并置顶分组，不写死出口）
  3. 全部应用（1 + 2）
  - 支持重复运行（幂等），不含任何订阅或节点敏感信息
#>
param(
    [string]$Choice = ""
)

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

$ProcessGroups = @("进程直连", "Local-7890", "Local-9999", "Local-20122", "Local-8899")
$LocalRuleBaseUrl = "https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules"
$LocalRuleSets = @(
    @{ Group = "Local-7890";  File = "local-7890.list" },
    @{ Group = "Local-9999";  File = "local-9999.list" },
    @{ Group = "Local-20122"; File = "local-20122.list" },
    @{ Group = "Local-8899";  File = "local-8899.list" }
)
$LocalLoopbackHosts = @(
    "localhost.weixin.qq.com=127.0.0.1",
    "localhost.work.weixin.qq.com=127.0.0.1",
    "localhost.ptlogin2.qq.com=127.0.0.1",
    "localhost.sec.qq.com=127.0.0.1",
    "localhost.wbridge.wps.cn=127.0.0.1",
    "*.localhost=127.0.0.1"
)
$LocalLoopbackFakeIpFilters = @(
    "localhost.weixin.qq.com",
    "localhost.work.weixin.qq.com",
    "localhost.ptlogin2.qq.com",
    "localhost.sec.qq.com",
    "localhost.wbridge.wps.cn"
)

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

function Get-BowelRoutes {
    $routesRaw = (& $bowel routes --json 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "无法读取 Bowel 当前路由组，请确认 Bowel 正在运行。输出：$routesRaw"
    }
    return ($routesRaw | ConvertFrom-Json).routes
}

function Get-BowelProviders {
    $raw = (& $bowel providers --json 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "无法读取 Bowel 当前 Provider，请确认 Bowel 正在运行。输出：$raw"
    }
    return ($raw | ConvertFrom-Json).providers
}

function Find-LocalProviderId {
    $providers = Get-BowelProviders
    $matched = $providers | Where-Object {
        ($_.source -and $_.source -match 'local-proxies\.yaml$') -or ($_.name -eq 'local-proxies')
    } | Select-Object -First 1
    if ($matched) {
        return [string]$matched.id
    }
    return ""
}

function Get-RouteAliases {
    param($Routes)
    $map = @{}
    foreach ($r in $Routes) {
        $ids = @()
        if ($r.id) { $ids += [string]$r.id }
        if ($r.name) { $ids += [string]$r.name }
        foreach ($k in $ids) {
            $map[$k] = $ids
        }
    }
    return $map
}

function Get-BowelExistingRuleKeys {
    param($Routes)
    $keys = @{}
    $rulesJsonRaw = (& $bowel rules list --json 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or -not $rulesJsonRaw.Trim()) {
        return $keys
    }
    $aliasMap = Get-RouteAliases -Routes $Routes
    $parsedRules = $rulesJsonRaw | ConvertFrom-Json
    $ruleItems = if ($null -ne $parsedRules.rules) { $parsedRules.rules } else { $parsedRules }
    foreach ($item in $ruleItems) {
        if (-not $item.route) { continue }
        $routeKey = [string]$item.route
        $routeNames = if ($aliasMap.ContainsKey($routeKey)) { $aliasMap[$routeKey] } else { @($routeKey) }

        $tokens = @()
        if ($item.kind -and $item.value) {
            $kind = ([string]$item.kind).ToLowerInvariant()
            $val = ([string]$item.value).ToLowerInvariant()
            $tokens += "$kind|$val"
            if ($kind -eq "geo") {
                $tokens += "geosite:$val"
            } elseif ($kind -eq "geoip") {
                $tokens += "geoip:$val"
            }
        }
        if ($item.pattern) { $tokens += ([string]$item.pattern).ToLowerInvariant() }
        if ($item.target)  { $tokens += ([string]$item.target).ToLowerInvariant() }

        foreach ($t in $tokens) {
            foreach ($rn in $routeNames) {
                $keys["$t|$rn"] = $true
            }
        }
    }
    return $keys
}

function Merge-BowelStringListSetting {
    param(
        [string]$Key,
        [string[]]$Items,
        [switch]$MatchBeforeEquals
    )
    $raw = (& $bowel settings get $Key --json 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "无法读取 Bowel 设置 $Key：$raw"
    }
    $obj = $raw | ConvertFrom-Json
    $current = $obj.$Key
    $merged = New-Object 'System.Collections.Generic.List[string]'
    $seen = @{}
    if ($null -ne $current) {
        foreach ($entry in @($current)) {
            $s = [string]$entry
            $merged.Add($s)
            $seen[$s.ToLowerInvariant()] = $true
            if ($MatchBeforeEquals -and $s.Contains("=")) {
                $hostKey = $s.Split("=", 2)[0].Trim().ToLowerInvariant()
                $seen["__key__:$hostKey"] = $true
            }
        }
    }

    $changed = $false
    foreach ($item in $Items) {
        $lower = $item.ToLowerInvariant()
        $dup = $seen.ContainsKey($lower)
        if (-not $dup -and $MatchBeforeEquals -and $item.Contains("=")) {
            $hostKey = $item.Split("=", 2)[0].Trim().ToLowerInvariant()
            $dup = $seen.ContainsKey("__key__:$hostKey")
        }
        if (-not $dup) {
            $merged.Add($item)
            $seen[$lower] = $true
            if ($MatchBeforeEquals -and $item.Contains("=")) {
                $hostKey = $item.Split("=", 2)[0].Trim().ToLowerInvariant()
                $seen["__key__:$hostKey"] = $true
            }
            $changed = $true
            Write-Host "[补齐 $Key] $item"
        } else {
            Write-Host "[已存在 $Key] $item"
        }
    }

    if ($changed) {
        $json = ConvertTo-Json -InputObject @($merged) -Compress
        # PowerShell 5.1 向原生 exe 传参时会剥离未转义双引号，此处转义为 \"
        $jsonArg = $json -replace '"', '\"'
        Invoke-Bowel @("settings", "set", $Key, $jsonArg)
    }
}

# 模块 1：基础分组与分流规则
function Apply-BaseRules {
    Write-Host "`n=== 应用模块 1：基础分组与分流规则 ==="

    $existingRoutes = Get-BowelRoutes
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

    # 若已存在前置进程分组，则 reject 排在最后一个前置分组之后，避免顶掉进程分组
    $existingRoutes = Get-BowelRoutes
    $existingNames = @($existingRoutes | ForEach-Object { $_.id }) + @($existingRoutes | ForEach-Object { $_.name })
    $anchor = ""
    foreach ($pg in $ProcessGroups) {
        if ($existingNames -contains $pg) {
            $anchor = $pg
        }
    }

    Write-Host "[调整顺序] 按 mihomo 优先级排列基础分组..."
    if ($anchor) {
        Invoke-Bowel @("route", "move", "reject", "--after", $anchor)
    } else {
        Invoke-Bowel @("route", "move", "reject", "--at", "1")
    }
    Invoke-Bowel @("route", "move", "Google", "--after", "reject")
    Invoke-Bowel @("route", "move", "Telegram", "--after", "Google")
    Invoke-Bowel @("route", "move", "ai", "--after", "Telegram")
    Invoke-Bowel @("route", "move", "media", "--after", "ai")
    Invoke-Bowel @("route", "move", "dev", "--after", "media")
    Invoke-Bowel @("route", "move", "微软服务", "--after", "dev")
    Invoke-Bowel @("route", "move", "苹果服务", "--after", "微软服务")
    Invoke-Bowel @("route", "move", "direct", "--after", "苹果服务")

    $existingRuleKeys = Get-BowelExistingRuleKeys -Routes $existingRoutes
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

    $followGroups = @("Google", "Telegram", "ai", "media", "dev", "微软服务", "苹果服务")
    foreach ($g in $followGroups) {
        Write-Host "[跟随默认出口] $g"
        Invoke-Bowel @("route", "follow", $g, "on")
    }

    Write-Host "[本机回环 DNS] 启用 useHosts 并增量补齐 hosts / fakeIpFilter"
    Invoke-Bowel @("settings", "set", "useHosts", "true")
    Merge-BowelStringListSetting -Key "hosts" -Items $LocalLoopbackHosts -MatchBeforeEquals
    Merge-BowelStringListSetting -Key "fakeIpFilter" -Items $LocalLoopbackFakeIpFilters

    Write-Host "[切换模式] rule"
    Invoke-Bowel @("mode", "rule")
    Write-Host "基础分组与分流规则配置完成。"
}

# 模块 2：本机端口与进程分流分组
function Apply-ProcessRules {
    Write-Host "`n=== 应用模块 2：本机端口与进程分流分组 ==="

    # 1. 幂等导入本机 SOCKS5 节点 Provider
    $localProxyFile = Join-Path $PSScriptRoot "local-proxies.yaml"
    if (-not (Test-Path $localProxyFile)) {
        throw "未找到本机节点文件：$localProxyFile"
    }

    $localProviderId = Find-LocalProviderId
    if (-not $localProviderId) {
        Write-Host "[导入节点] $localProxyFile"
        Invoke-Bowel @("providers", "add", $localProxyFile)
        $localProviderId = Find-LocalProviderId
    } else {
        Write-Host "[已存在] 本机节点 Provider ($localProviderId)"
    }

    # 2. 新建缺失的前置分组并置顶
    $existingRoutes = Get-BowelRoutes
    $existingNames = @($existingRoutes | ForEach-Object { $_.id }) + @($existingRoutes | ForEach-Object { $_.name })

    foreach ($g in $ProcessGroups) {
        if ($existingNames -notcontains $g) {
            Write-Host "[新建分组] $g"
            Invoke-Bowel @("route", "new", $g)
        } else {
            Write-Host "[已存在] 分组 $g"
        }
    }

    Write-Host "[调整顺序] 置顶进程直连与本机端口分组..."
    Invoke-Bowel @("route", "move", "进程直连", "--at", "1")
    Invoke-Bowel @("route", "move", "Local-7890", "--after", "进程直连")
    Invoke-Bowel @("route", "move", "Local-9999", "--after", "Local-7890")
    Invoke-Bowel @("route", "move", "Local-20122", "--after", "Local-9999")
    Invoke-Bowel @("route", "move", "Local-8899", "--after", "Local-20122")

    # 3. 配置进程直连分组（防 TUN 死循环核心进程 + ToDesk）
    Write-Host "[设为直连] 进程直连"
    Invoke-Bowel @("route", "direct", "进程直连", "on")

    $existingRoutes = Get-BowelRoutes
    $existingRuleKeys = Get-BowelExistingRuleKeys -Routes $existingRoutes
    $directApps = @(
        "xray.exe",
        "sing-box.exe",
        "verge-mihomo.exe",
        "mihomo.exe",
        "FlClashCore.exe",
        "ToDesk.exe",
        "ToDesk_Service.exe",
        "ToDesk_Session.exe"
    )
    foreach ($proc in $directApps) {
        $key = "app|$($proc.ToLowerInvariant())|进程直连"
        if ($existingRuleKeys.ContainsKey($key)) {
            Write-Host "[已存在] 应用 $proc -> 进程直连"
            continue
        }
        Write-Host "[添加应用规则] $proc -> 进程直连"
        Invoke-Bowel @("rules", "add", $proc, "进程直连", "--kind", "app")
    }

    # 4. 不写死 Local-* 分组出口，仅在自动测速范围中排除本机端口 Provider
    if ($localProviderId) {
        $routesNow = Get-BowelRoutes
        foreach ($r in $routesNow) {
            if (-not $r.direct -and -not $r.reject) {
                Write-Host "[排除自动测速] $($r.name) 排除本机端口 Provider ($localProviderId)"
                Invoke-Bowel @("route", "scope", [string]$r.id, "--providers", $localProviderId, "--except")
            }
        }
    } else {
        Write-Warning "未能获取本机节点 Provider ID，已跳过自动测速范围排除。"
    }

    Write-Host "[切换模式] rule"
    Invoke-Bowel @("mode", "rule")

    Write-Host "`n本机端口与进程分流分组配置完成。"
    Write-Host "请在 Bowel 界面对应分组中点击「导入规则集」并粘贴以下链接（复用 clash/rules）："
    foreach ($item in $LocalRuleSets) {
        Write-Host ("  - {0,-11} : {1}/{2}" -f $item.Group, $LocalRuleBaseUrl, $item.File)
    }
    Write-Host "说明：各 Local-* 分组出口未写死，可随时自由选择任意本机端口、机场节点或 Bowel 出口模式。"
}

# 交互式菜单
if (-not $Choice) {
    Write-Host "请选择要应用的 Bowel 配置："
    Write-Host "  1. 仅应用「基础分组与分流规则」（Google / Telegram / AI / 流媒体 / 开发 / 微软 / 苹果）"
    Write-Host "  2. 仅应用「本机端口与进程分流分组」（进程直连 + Local-7890/9999/20122/8899，置顶）"
    Write-Host "  3. 全部应用（1 + 2）"
    Write-Host "  0. 退出"
    $Choice = (Read-Host "请输入选项 [0-3]").Trim()
}

switch ($Choice) {
    "1" { Apply-BaseRules }
    "2" { Apply-ProcessRules }
    "3" {
        Apply-BaseRules
        Apply-ProcessRules
    }
    "0" {
        Write-Host "已退出。"
        exit 0
    }
    default {
        Write-Error "无效选项：$Choice，请输入 0、1、2 或 3。"
        exit 1
    }
}
