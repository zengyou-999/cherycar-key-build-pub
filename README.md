# CheryCar 数字钥匙构建源码（公开构建仓库）

这个仓库**只放源码**，不含任何 ipa、VIN、手机号或车辆信息。

- 输入文件放在私有仓库 `cherycar-key-build`
- 构建时通过仓库 Secrets 里的令牌临时拉取
- 编译出的 ipa 回传到私有仓库的 `out/cherycar_key.ipa`
- 公开仓库用 macOS runner 免费额度，私有仓库不消耗 macOS 分钟

## 手动构建

Actions → 「构建注入版 CheryCar」→ Run workflow。

日志里若出现编译错误，把 `otool -L` 附近的报错记下来即可。

## 目录

```
.github/workflows/build.yml   构建流程
injection/                    注入入口
module/                       数字钥匙模块
scripts/build_injected_ipa.sh 构建脚本
```
