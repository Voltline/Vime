# Vime 文档

这里维护与当前代码相符的使用说明、开发流程和设计约定。产品介绍及安装入口见仓库 [README](../README.md)（另有 [繁體中文](i18n/README.zh-Hant.md)、[English](i18n/README.en.md)、[日本語](i18n/README.ja.md)、[한국어](i18n/README.ko.md)）。

## 使用指南

- [App 设置](Guides/AppSettings.md)：试打、定制、输入法、中日韩英输入选项与设置导航
- [隐私政策](Guides/Privacy.md)：与 App 内政策一致的公开文本（另有 [繁體中文](Guides/Privacy.zh-Hant.md)、[日本語](Guides/Privacy.ja.md)、[English](Guides/Privacy.en.md)、[한국어](Guides/Privacy.ko.md)）

- [自定义皮肤](Guides/CustomSkins.md)：创建、分享、导入导出及文件格式。
- [用户词典](Guides/UserDictionary.md)：日语与中文词典、学到的词、导入导出格式。
- [无障碍](Guides/Accessibility.md)：VoiceOver、动态字体、粗体文本与增强对比度的支持范围。

## 开发指南

- [项目目录](ProjectLayout.md)：App、扩展、共享代码、资源和测试的职责。
- [开发与验证](Development.md)：构建、真实键盘扩展测试、资源校验与发布检查。
- [工程流程](Process/README.md)：单测分级、测评预设、截图步骤、编译目录与磁盘清理；agent 按这里的脚本工作。
- [端侧语言模型](Models/OnDeviceModels.md)：日语和中文模型的资源、用途、时限及替换流程。
- [候选质量基准](Models/CandidateBenchmark.md)：逐键测量 top-1 / top-3、部分文节和输入中预测，数据来源与许可。

## 架构

- [输入与宿主](Architecture/InputPipeline.md)：组合状态、分段转换、提交和异步身份。
- [候选与联想](Architecture/Candidates.md)：生成、统一排序、纠错和确认后联想。
- [学习与个性化](Architecture/Personalization.md)：可信确认、两套学习机制及持久化。
- [输入后端接口](Architecture/InputBackends.md)：语言接口、候选 token 和后端接入约定。
- [表情显示](Architecture/EmojiRendering.md)：入屏准备、异步预取、内存边界及验证。
- [输入引擎独立计划](Architecture/EngineRepository.md)：与 Vime for Android 共用引擎的现状，以及整理成独立 Swift 包、再拆成独立仓库的步骤（计划中）。

## 文档维护

公开文档描述当前行为、接口和可复现流程。功能变更应更新对应主题，避免在 README 中追加实施对话、任务清单或逐次验收日志。稳定的测试输入、参考输出和资源来源仍随代码维护在 `Tests`、`Shared/Resources` 中。

个人计划、协作记录、审阅意见、运行日志、截图和临时交付文件放在 `Docs/internalDocs/`。该目录已加入 Git 忽略规则，不作为构建或公开文档的依赖；保留项目设计所需的结论时，应整理进上述主题文档。历史记录对应写成时的版本。
