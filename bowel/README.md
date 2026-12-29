# Bowel 进程规则集速查

复用 `clash/rules/` 下的 `.list` 规则集，在 Bowel 对应路由组导入一次后会自动更新。

## 规则集链接

| 分组 | 规则集链接 | 说明 |
| --- | --- | --- |
| `进程直连` | `https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules/direct.list` | ToDesk / StarDesk 等直连应用进程（Windows / macOS） |
| `Local-7890` | `https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules/local-7890.list` | 预留 |
| `Local-9999` | `https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules/local-9999.list` | Chrome Dev / Antigravity / OpenAI Codex 等 |
| `Local-20122` | `https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules/local-20122.list` | 预留 |
| `Local-8899` | `https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules/local-8899.list` | Chrome Canary |

## 使用备忘

- **初始化脚本**：
  - Windows：`.\bowel\setup-rules.ps1`
  - macOS / Linux：`bash ./bowel/setup-rules.sh`
- **导入入口**：Bowel `路由组 → 对应分组 → 规则 → + 导入规则集`，粘贴上方对应链接即可。
