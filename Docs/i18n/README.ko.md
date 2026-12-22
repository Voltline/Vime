<div align="center">

<img src="../../site/static/logo.svg" width="128" height="128" alt="Vime">

# Vime

[简体中文](../../README.md) | [繁體中文](README.zh-Hant.md) | [English](README.en.md) | [日本語](README.ja.md) | **한국어**

<a href="https://apps.apple.com/kr/app/id6819158776"><img src="https://toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/ko-kr" width="110" alt="App Store에서 다운로드"></a>

[![TestFlight](https://img.shields.io/badge/TestFlight-%EB%B2%A0%ED%83%80%20%EC%B0%B8%EC%97%AC-0D96F6?logo=apple&logoColor=white)](https://testflight.apple.com/join/uqGa97xg) [![App Store](https://img.shields.io/itunes/v/6819158776?label=App%20Store)](https://apps.apple.com/kr/app/id6819158776) ![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue) ![Swift](https://img.shields.io/badge/Swift-UIKit%20%2B%20SwiftUI-orange) ![License](https://img.shields.io/badge/license-GPL--3.0--or--later-green)

</div>

Vime은 완전히 오프라인으로 동작하는 iPhone과 iPad용 다국어 키보드로, 일본어, 중국어, 한국어, 영어를 입력할 수 있습니다. 일본어는 로마자 QWERTY와 가나 12키 두 가지 배열을 지원하며, 히라가나·가타카나·영문을 언제든지 전환할 수 있습니다. 중국어는 전병·쌍병·9키 병음, 오필, 주음부호, 창힐, 속성, 광둥어 병음(Jyutping)으로 간체나 번체를 입력할 수 있고, 한국어는 두벌식과 천지인 자판을 씁니다. 가나 한자 변환은 [azooKey](https://github.com/azooKey/AzooKeyKanaKanjiConverter) 사전 엔진을, 중국어 입력은 [librime](https://github.com/rime/librime)을 기반으로 합니다. 일본어와 중국어에는 각각 기기 내 소형 Core ML 언어 모델이 있어 앞 문맥에 맞춰 후보를 다시 정렬하고, 텍스트를 확정하면 다음 단어를 제안합니다. 변환, 교정, 학습, 제안은 모두 기기에서 처리되며 입력 내용은 업로드되지 않습니다.

앱에서는 설정 안내, 입력 연습, 외관 사용자화와 각종 설정을 할 수 있습니다. 키보드 확장 프로그램은 서드파티 키보드를 허용하는 모든 앱에서 사용할 수 있습니다.

## 주요 기능

### 입력

- **일본어**: 로마자 전체 키보드 또는 가나 12키. 12키에서는 상하좌우로 플릭하거나 같은 키를 연속으로 탭해 입력합니다. 입력하는 즉시 가나가 표시되고, 변환은 백그라운드에서 진행되어 입력을 방해하지 않습니다.
- **영어**: 일본어에서 한 번의 탭으로 전환하며, 후보 막대에 단어 완성이 표시됩니다. 밀어서 입력을 켜면 글자를 따라 밀기만 해도 단어가 입력됩니다.
- **한국어**: 두벌식 또는 천지인 자판으로 입력하며, 단어·조사 자동 완성, 오타 교정, 다음 단어 제안, 기기 내 학습을 지원합니다.
- **iPad**: 시스템 키보드에 가까운 전체 크기 자판을 쓰고, 13인치에서는 숫자 줄도 있습니다.

### 변환과 후보

- **스마트 순위**: 기기 내 언어 모델이 앞 문맥을 고려해 일본어와 중국어 후보를 다시 정렬합니다. 끌 수도 있습니다.
- **문장 전체 변환과 분절 변환**: 후보를 펼치면 첫 분절의 범위를 조절할 수 있고, 한 분절씩 확정할 수 있습니다.
- **라이브 변환(ライブ変換)** (기본값 꺼짐): 스페이스를 누르지 않아도 입력하는 동안 변환 결과를 바로 보여 줍니다. 설정이나 키보드 빠른 설정에서 켤 수 있습니다.
- **교정 후보**: 옆 키를 잘못 누르거나 비슷한 발음을 혼동한 경우를 후보로 보여 주며, 직접 선택할 때만 적용합니다.
- **다음 단어 제안**: 텍스트를 확정하면 후보 막대에 이어질 만한 단어가 표시되고, 탭하면 바로 이어서 입력할 수 있습니다.
- **가타카나와 영어 상호 변환**: 가타카나 외래어를 원래 영어 단어로 바꾸거나, 반대로 바꿀 수 있습니다.
- **일본어에서 병음으로 찾기**: 읽는 법을 모르는 한자어를 중국어 병음으로 찾을 수 있습니다(예: `jiancha` → 検察). 후보에 가나 읽기를 표시하고, 중국어와 뜻이 다른 단어는 따로 알려 줍니다.

### 중국어 입력

- **병음**: 전병, 쌍병(소학·자연마·Microsoft·Sogou·지능 ABC·Pinyin Jiajia), 9키를 지원합니다. 문장 단위로 입력하거나 성모만 입력할 수 있고, 영어 단어도 그대로 섞어 쓸 수 있습니다.
- **오필**: 오필자형 86판. z 뒤에 병음을 입력하면 분해하기 어려운 글자를 역검색할 수 있습니다.
- **주음부호·창힐·속성**: 주음부호는 대만 표준 자판, 창힐은 5세대이며, 기본값은 번체입니다.
- **광둥어 병음(Jyutping)**: 홍콩 번체로 광둥어를 입력하며, 성조는 넣어도 되고 빼도 됩니다.
- **병음 오타 교정**: 옆 키 오타, 글자 순서 바뀜, 한 글자 누락이나 추가가 있어도 원하는 단어를 찾습니다. 문장 안의 오타도 고친 후보를 보여 줍니다.
- **퍼지 병음**: z/zh·c/ch·s/sh, 앞뒤 비음, n/l·f/h·r/l을 각각 켤 수 있습니다.
- **간체·번체 전환**: 도구 막대의 「简 / 繁」 버튼으로 전환합니다.
- **다시 변환**: 중국어를 30자까지 선택해 글자를 다시 고르거나, 탭 한 번으로 원래 글자로 되돌릴 수 있습니다.
- **기기 내 학습**: 선택한 단어일수록 위에 표시되고, 확정 직후 지운 단어는 기억하지 않습니다. 학습한 단어는 확인하고 삭제하거나 가져오고 내보낼 수 있습니다.

### 편의 기능

- **사용자 사전**: 일본어용과 중국어용이 따로 있으며, Google 일본어 입력·Microsoft IME·ATOK·macOS 사전과 .scel 셀 사전을 가져올 수 있습니다. iOS 텍스트 대치도 그대로 사용할 수 있습니다.
- **클립보드 제안**(기본값 꺼짐): 새로 복사한 텍스트가 후보 막대에 표시됩니다. 최근 24시간의 기록은 이 기기에만 보관됩니다.
- **텍스트 편집 패널**: 화살표 키, 단어 단위 이동, 줄 처음과 끝으로 이동해 커서를 옮기고, 붙여넣기도 할 수 있습니다.
- **숫자 페이지 계산**: `1+1`을 입력하면 `2`와 `1+1=2`를 후보로 보여 줍니다.
- **기호 패널**: 카테고리별 기호, 이모지, 카오모지. 숫자 페이지 왼쪽 열의 기호는 원하는 대로 바꿀 수 있습니다.

### 사용자화

- **사용자 키보드**: iPhone에서 키를 직접 배치하고 언어 전환 키도 넣을 수 있으며, 내보내서 다른 사람과 공유할 수 있습니다.
- **모양**: 기본 스킨 외에 배경, 키 이미지, 색상을 직접 설정한 스킨을 만들어 공유할 수 있습니다. 글꼴은 키와 후보 막대에 따로 지정할 수 있습니다.
- **키감**: 드래그로 키보드 높이를 조절하고, 여러 가지 키 소리와 햅틱의 느낌, 강도를 고를 수 있습니다.
- **손쉬운 사용**: VoiceOver, 가장 큰 손쉬운 사용 텍스트 크기, 볼드체 텍스트, 대비 증가를 지원합니다.

앱은 简体中文, 繁體中文, 日本語, English, 한국어를 지원합니다. 처음 열면 키보드를 켜는 방법을 안내하고, 입력 연습도 제공합니다.

## 설치와 활성화

[App Store에서 다운로드](https://apps.apple.com/kr/app/id6819158776)할 수 있습니다. 소스에서 빌드하는 방법은 다음과 같습니다.

iOS 18 이상과 프로젝트의 SDK를 지원하는 Xcode가 필요합니다.

1. Xcode에서 [Vime.xcodeproj](../../Vime.xcodeproj)를 열고 `Vime` 스킴을 선택합니다. 첫 빌드에서 고정된 버전의 SwiftPM 의존성을 가져오며, 모델과 토크나이저 리소스는 저장소에 포함되어 있습니다.
2. 실제 기기에 설치하기 전에 앱과 `VimeKeyboard` 확장 프로그램의 서명을 설정합니다. 두 대상은 같은 App Group(현재 `group.com.Voltline.Vime`)을 사용해야 합니다. 자세한 내용은 [개발 가이드](../Development.md)(중국어)를 참고하세요.
3. 앱을 실행하고 홈 화면의 안내를 따르거나, 「설정 → 일반 → 키보드 → 키보드 → 새로운 키보드 추가」에서 직접 Vime을 추가합니다.
4. 아무 입력란에서 지구본 키를 길게 누르고 「Vime」을 선택합니다.

기본적인 오프라인 입력에는 「전체 접근 허용」이 필요하지 않습니다. 키 소리와 햅틱, 앱과 키보드 간 설정 공유, 사용자 스킨과 가져온 글꼴, 사용자 사전 동기화, 클립보드 제안에는 전체 접근 허용이 필요합니다. 설정을 바꾼 뒤에는 다른 키보드로 전환했다가 다시 돌아오면 확장 프로그램이 설정을 다시 읽습니다.

## 기본 조작

| 조작 | 동작 |
| --- | --- |
| 로마자 입력 | 가나를 즉시 표시하고, 완성되지 않은 자음은 로마자로 유지 |
| 12키 탭 / 플릭 | 탭하면 あ단, 플릭하면 다른 단. 같은 키를 연속으로 탭하면 차례로 전환 |
| `↶` / `゛゜小` / `→` | 토글을 하나 되돌리기 / 탁음·반탁음·작은 글자 전환 / 토글을 끝내고 같은 키로 새 글자 입력 |
| 스페이스 | 변환을 시작하고, 다시 누르면 다음 후보. 입력 중인 글자가 없으면 공백을 입력하며, 일본어 모드에서는 반각과 전각을 설정에서 고를 수 있고 Shift + 스페이스로 다른 폭을 입력 |
| 후보 탭 | 그 후보를 확정. 분절 변환 중에는 나머지가 변환 상태로 유지 |
| 펼치기 → `−` / `+` / 문장 전체 | 첫 분절의 범위를 조절하거나 문장 전체 변환으로 복귀. 스크롤하면 더 많은 후보 |
| 리턴 / 確定 | 선택한 후보나 입력 중인 가나를 확정. 입력 중인 글자가 없으면 호스트 앱의 리턴 동작 실행 |
| 삭제 / 삭제 길게 누르기 | 한 글자 삭제 / 연속 삭제 |
| `あ` / `ア`, 언어 키 | 히라가나·가타카나 전환, 또는 일본어·영어 전환 |
| 언어 키 위로 밀기 | 켜 둔 언어 사이에서 전환 |
| `简` / `繁` | 중국어 모드에서 간체·번체 전환 |
| 영문 키 위로 플릭, 키 위 가로 스와이프, 스페이스 드래그 | 기호 입력, 커서 이동 |
| 숫자 키, 이모지 키 | 숫자 페이지, 기호, 이모지 패널 열기 |
| 왼쪽 위 Vime 로고 | 빠른 설정: 클립보드 기록, 소리 및 햅틱, 숫자 배열, 라이브 변환, 한 손 키보드, 입력 언어 |

후보의 품질은 사전, 문맥, 검색 시간 제한의 영향을 받으므로 모든 단어나 오타에서 이상적인 결과가 나오지는 않습니다. macOS 버전은 제공하지 않습니다.

## 개인정보

- 변환, 교정, 순위 결정, 제안, 학습은 모두 기기에서 이루어집니다. Vime에는 네트워크 통신 코드가 없으며, 입력하거나 복사한 내용을 업로드하지 않습니다.
- 학습 데이터, 사용자 사전, 스킨은 App Group 공유 컨테이너에 저장되며, 클립보드 기록은 시스템 백업에서 제외됩니다.
- 자세한 내용은 [개인정보 처리방침](../Guides/Privacy.ko.md)을 참고하세요([简体中文](../Guides/Privacy.md), [繁體中文](../Guides/Privacy.zh-Hant.md), [日本語](../Guides/Privacy.ja.md), [English](../Guides/Privacy.en.md) 버전도 있습니다).

## 프로젝트 구조

| 폴더 | 내용 |
| --- | --- |
| `Vime/` | 앱(SwiftUI): 홈, 설정 안내, 사용자화, 설정, 정보 |
| `Keyboard/` | 키보드 확장 프로그램 진입점 `KeyboardViewController` |
| `Shared/` | 키보드 UI, 시스템 연동, 리소스 |
| `Packages/VimeEngine/` | 입력 세션, 후보, 언어 모델, 공용 설정 |
| `Tests/` | 엔진, 후보, 세션, UI 구성 요소, 확장 프로그램의 XCTest |
| `Packages/VimeEngine/Dependencies/` | 내장 SentencePiece 토크나이저와 중국어 입력용 librime(`VimeRime`) |
| `Scripts/` | 리소스 생성, 모델 및 앱 리소스 검증, 재현 가능한 테스트 실행 |
| `Docs/` | 사용 안내, 개발 절차, 아키텍처 문서(중국어) |

## 개발

```bash
python3 Scripts/validate_model_resources.py
```

```bash
python3 Scripts/validate_app_resources.py
```

앞의 스크립트는 모델 manifest, 토크나이저, SHA256을 검증하고, 뒤의 스크립트는 라이선스 고지, 개인정보 처리방침, 현지화 카탈로그가 빠짐없이 갖춰졌는지 검증합니다. UI 문자열은 `Shared/Resources/Localizable.xcstrings`에 모여 있으며, 새 문자열에는 다섯 언어의 번역이 모두 필요합니다. 전체 테스트 절차(`Scripts/verify_review.sh`), 실제 키보드 확장 프로그램에서 확인하는 방법과 문제 해결 방법은 [개발 가이드](../Development.md)에 있습니다.

## 문서

자세한 문서는 중국어로 작성되어 있습니다.

- [문서 목록](../README.md)
- 사용: [앱 설정](../Guides/AppSettings.md) · [사용자 스킨](../Guides/CustomSkins.md) · [사용자 사전](../Guides/UserDictionary.md) · [손쉬운 사용](../Guides/Accessibility.md)
- 개발: [프로젝트 구조](../ProjectLayout.md) · [개발과 검증](../Development.md) · [기기 내 언어 모델](../Models/OnDeviceModels.md)
- 아키텍처: [입력과 호스트](../Architecture/InputPipeline.md) · [후보와 제안](../Architecture/Candidates.md) · [학습과 개인화](../Architecture/Personalization.md) · [입력 백엔드](../Architecture/InputBackends.md) · [이모지 표시](../Architecture/EmojiRendering.md)

## 라이선스와 감사의 말

Vime은 [GPL-3.0-or-later](../../LICENSE)로 배포되며, GPLv3 제7조에 따른 추가 허가로 대응하는 소스 코드를 함께 제공하는 조건에서 App Store 등 앱 스토어를 통한 배포를 허용합니다([LICENSE-EXCEPTION](../../LICENSE-EXCEPTION) 참고). 2026-10-22 이전 버전은 GPL-2.0-only로 배포되었습니다. 함께 포함된 일본어 모델 [VimeML](https://github.com/Voltline/VimeML)도 같은 라이선스를 따르며, 학습 데이터의 저작자 표시는 서드파티 고지에 있습니다. 가나 한자 변환에는 [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)를, 토큰화에는 [SentencePiece](https://github.com/google/sentencepiece)를 사용합니다. 중국어 입력에는 [librime](https://github.com/rime/librime)과 [OpenCC](https://github.com/BYVoid/OpenCC)를 사용하며, 병음 사전은 CC BY-SA 4.0 데이터를 포함하므로 같은 라이선스로 배포합니다. 서드파티 코드와 데이터의 라이선스, 감사의 말, 출처는 [ThirdPartyNotices.txt](../../Shared/Resources/ThirdPartyNotices.txt), [SentencePiece LICENSE](../../Packages/VimeEngine/Dependencies/VimeSentencePiece/LICENSE), [언어 리소스 출처 목록](../../Shared/Resources/LanguageResourceSources.json)에 정리되어 있으며, 앱의 「설정 → Vime에 관하여 → 오픈 소스 라이선스」에서도 전문을 볼 수 있습니다.
