# LUT 预览

在“媒体”页点工具栏里的 LUT 选择器，在弹出面板底部点“管理 LUT 库”，导入 `.cube` 文件或文件夹。文件夹会递归扫描；导入的副本保存在 `~/Library/Application Support/com.jiguang.NEV2R3D/LUTs`，因此原文件移走后仍可使用。

使用 LUT 选择器按名称搜索并选择效果。“启用 LUT”开关用于与原始预览比较。选择和开关状态全局共用，重启后保留。删除当前 LUT 会关闭效果；删除只影响库内副本。

支持 2–65 点的标准 3D `.cube`，包括 `DOMAIN_MIN` / `DOMAIN_MAX`。不支持 1D、混合或扩展格式。相同文件内容只导入一次；名称后的摘要用于区分同名 LUT。

预览按 N-Log → Rec.709 SDR 的单个 LUT 使用，不自动识别素材的 Log 类型或叠加其他色彩转换。适用于 MP4/MOV/M4V，包括 NEV 匹配的代理；不对临时 R3D/RAW 预览套用。LUT 不会写入转换文件。

## 开发验证

本机默认 Command Line Tools 缺少 SwiftUI 宏插件，使用已安装的 Xcode：

```sh
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift test
scripts/package_release.sh
```

打包脚本在默认工具链为 Command Line Tools 时优先使用已安装的 Xcode，不修改全局 xcode-select 设置。

自动测试覆盖解析维度与通道顺序、无效输入、真实 Core Image 像素运算、输入范围、导入去重、状态持久化、删除、中英文资源，以及 BT.2020 标记的合成视频经过解码和自定义合成器后的像素结果。

实机验收还需使用实际 N-Log MP4 与对应 LUT，在 Resolve 中关闭额外自动色彩转换，比较相同帧的灰阶、肤色和高光。合成视频测试不能替代这项检查。还应检查实际素材播放时切换 LUT、暂停刷新、快速切片、拖动进度和全屏；打开搜索和管理界面时，方向键与空格应仅作用于当前界面。

## 色彩管线

自定义 AVVideoCompositing 合成器接收源 YUV 帧，启用广色域/HDR 源帧支持，保留源帧色彩信息。合成对象不设置目标色彩属性，以免 AVFoundation 在 LUT 前预转换输入。Core Image 使用无色彩管理上下文处理编码 RGB 数值，完成 LUT 后将输出像素标记为 Rec.709。每个请求创建独立滤镜，复用线程安全的 CIContext；串行渲染队列和取消代次避免过期请求输出。
