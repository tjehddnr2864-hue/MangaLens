# MangaLens & MangaLensStudio

만화의 대사를 원래 자리에 한국어로 번역·역식해 주는 **Safari 확장프로그램 (`MangaLens`)**과 **macOS 네이티브 번역·역식 앱 (`MangaLensStudio`)** 저장소입니다. 두 프로젝트는 공통 검출·OCR·지우기 엔진(`MangaCore`)을 공유합니다.

## 프로젝트 구조

| 경로 | 역할 |
| --- | --- |
| `MangaCore/` | 공통 Swift 패키지: ONNX 말풍선/텍스트 검출(`TextDetector`), Apple OCR(`PageReader`), 배경 복원·글자 지우기(`Eraser`), 확장 네이티브 브리지(`PageService`) |
| `web/` | Safari 확장프로그램 JS/HTML/CSS. `lib/`는 순수 모듈(테스트 가능), `content/`는 페이지 주입 소스 |
| `web/content.js` | 자동 생성 번들. `content/` 수정 후 반드시 `node scripts/build_content.mjs` 실행 |
| `MangaLens/` | Safari 확장프로그램 Xcode 프로젝트 (macOS + iOS 공통) |
| `MangaLensStudio/` | macOS SwiftUI 로컬 번역·역식 앱 (`Models/ProviderModels.swift`, `SettingsModels.swift`, `LibraryModels.swift`, `Views/MainView.swift`, `TranslateWorkspaceView.swift`, `LibraryGridView.swift`, `BookmarksListView.swift`, `ViewerWindow.swift`, `EditorWindow.swift`, `SettingsView.swift`) |
| `scripts/` | 빌드(`build_mac.sh`, `install_iphone.sh`), 전체 테스트(`test_all.sh`), 배포 패키징(`package_release.sh`) |
| `test/` | 확장프로그램 Node.js 단위 테스트 (`node --test test/*.test.js`) |

## 자주 쓰는 명령어

```bash
# 전체 테스트 (content.js 빌드 + JS 60개 + MangaCore 18개 + MangaLensStudio 11개)
bash scripts/test_all.sh

# Mac Safari 확장프로그램 빌드 및 /Applications 설치
bash scripts/build_mac.sh

# iPhone Safari 확장프로그램 설치 및 7일 갱신 (개발자 모드 필요)
bash scripts/install_iphone.sh

# MangaLensStudio.app 릴리즈 빌드 (버전은 web/manifest.json 자동 참조)
bash MangaLensStudio/build_app.sh

# 전체 배포 패키지 생성 (../dist/ 에 Mac/Windows/iOS/MangaLensStudio 생성)
bash scripts/package_release.sh
```

## 핵심 설계 규칙 (수정 시 유지할 불변 조건)

1. **단일 버전 소스**: 릴리즈 버전은 `web/manifest.json`의 `"version"`을 기준으로 관리하며, `MangaLensStudio/build_app.sh`와 `scripts/package_release.sh`가 이를 자동으로 읽습니다.
2. **OS별 코어·메모리 분리 (`PageService.swift`, `web/lib/settings.js`)**:
   - **iOS**: Safari 앱 확장(`NSExtension`)의 Jetsam 메모리 한도 보호를 위해 경량 모드 ON/OFF와 관계없이 항상 **코어 1개 + `lowMemory: true`** 유지 (경량 OFF 시 동시 2쪽 / 최대 10MP).
   - **macOS**: 경량 모드 ON 시 **1코어**, 경량 모드 OFF 시 **2코어 병렬** (동시 3쪽 / 미리 2쪽).
3. **영역 ID 일치 (`keepWeak: true`)**: `PageReader.read(..., keepWeak: true)`와 `PageReader.erase(...)`가 동일한 말풍선 ID(`r01`, `r02`…)를 공유해야 지운 영역과 번역 텍스트가 어긋나지 않습니다.
4. **추천 번역 모델 & 무검열 구분**: `web/lib/models.js`와 `MangaLensStudio/.../ProviderModels.swift`가 동일한 7개 추천 라인업(`DeepSeek Flash`, `DeepSeek Flash Uncensored`, `GPT 6-Luna`, `Claude Haiku 5.5`, `Grok 4.1-fast`, `Gemini 3 Flash`, `Gemma 4`)을 상단에 정렬하며, 비공식 API의 DeepSeek 무검열 모델은 제공자 접두사(`[arnict]`, `[dealignai]` 등)로 구분합니다.
5. **보안·저장소**: API 키는 기기의 Keychain에만 저장하며 소스·설정 파일에 남기지 않습니다. 기본·권장 OCR 방식은 **Apple OCR만 (`device`)**입니다.
