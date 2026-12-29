# MangaCore

만화 한 쪽에서 글자 위치를 찾고 Apple OCR 두 개로 교차 확인하는 공용 코드와, 이를 Mac에서 시험하는 명령줄 도구 `mangacli`.

## 준비

`../vendor`에 아래 파일이 필요하다. iOS용은 iPhone 빌드에만 쓴다. 저장소에는 넣지 않는다.

| 위치 | 파일 | SHA-256 |
| --- | --- | --- |
| `vendor/detector/` | [detector-v4-s_int8.onnx](https://huggingface.co/ogkalu/comic-text-and-bubble-detector) (Apache-2.0) | `5fe9e4f576e49d4e7e8b0e029d6d3cdc252abd4694113e1cae120e62c931ea79` |
| `vendor/onnxruntime/` | [onnxruntime-osx-arm64-1.32.0.tgz](https://github.com/microsoft/onnxruntime/releases/tag/v1.32.0)를 푼 내용 (MIT) | `8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043` |
| `vendor/onnxruntime-ios/` | [Microsoft.ML.OnnxRuntime 1.32.0](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime/1.32.0) 안의 `runtimes/ios/native/onnxruntime.xcframework.zip`을 푼 내용 (MIT) | `339162cb352a4220321548b8387bc753e1b845633106c8c9cb9791ef2668b65e` |

## 사용

```bash
swift build -c release --package-path MangaCore
MangaCore/.build/release/mangacli 만화폴더 --out out/이름
swift test --package-path MangaCore
```

이미지마다 `<이름>.json`과 `<이름>.annotated.png`를 만든다. 표시 색은 초록(두 OCR 일치), 주황(불일치), 빨강(읽지 못함), 파랑(말풍선)이다.

이미지 옆에 `<이름>.truth.json`이 있으면 정확도를 계산한다. 형식은 `[{"id", "kind": "speech" | "monologue" | "sfx", "text", "box": [x0, y0, x1, y1]}]`이고, 좌표는 왼쪽 위를 원점으로 한 0~1 비율이다.
