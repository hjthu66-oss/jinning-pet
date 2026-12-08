# 贡献

## 提交前

1. `powershell -ExecutionPolicy Bypass -File scripts\verify-pet.ps1` 必须全绿。
2. 改 `.ps1` 必须保留 UTF-8 BOM（PS 5.1 会把无 BOM 中文当乱码）。
3. 新增工具先查重（重名会导致整轮 API 400）。
4. 不要在代码里写死个人路径、QQ 号、密钥。

## 提交信息

`type(scope): 说明`，type 用 feat / fix / docs / chore / refactor / test。

## 代码风格

- PowerShell 5.1 兼容；避免 `??`、三元等 7.x 语法。
- Python 3.11+，只用标准库 + 已有依赖。
- 文档优先中文，专有名词保留英文。
