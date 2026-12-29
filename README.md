# MangaLens

만화의 대사를 원래 자리에 한국어로 보여 주는 Safari 확장. macOS와 iOS가 같은 코드를 쓴다.

| 위치 | 내용 |
| --- | --- |
| `web/` | 확장. `lib/`는 브라우저 없이도 시험할 수 있는 모듈, `content/`는 웹페이지에 들어가는 코드 |
| `web/content.js` | 자동으로 만든 파일. `node scripts/build_content.mjs`로 다시 만든다 |
| `MangaCore/` | 검출, Apple OCR, 글자 지우기 (Swift). 준비물은 그 안의 README 참고 |
| `MangaLens/` | Xcode 프로젝트 |

```bash
bash scripts/build_mac.sh        # 빌드해 /Applications에 설치하고 Safari에 등록
bash scripts/install_iphone.sh   # 연결한 iPhone에 설치하고 기한을 7일로 갱신 (개발자 모드 필요)
node --test                      # JS 시험
swift test --package-path MangaCore
node scripts/test_site.mjs       # 시험용 만화 사이트 http://localhost:8942
```

시험 사이트 주소에 `?mock=1`을 붙이면 확장과 API 없이 전체 흐름을 볼 수 있다. `&refuse=1`은 첫 번역 모델이 거절하는 상황, `&phone=1`은 휴대폰, `&fast=1`은 빠른 응답을 흉내 낸다. `/long?auto=1`은 50쪽을 스스로 넘기며 걸린 시간을 `/report`에 남긴다. 모두 `mangacli` 빌드와 `samples/real`, 번역 실측 결과가 필요하다.

## 연결과 모델

모든 API 서비스(Baze API, OpenRouter, Google AI Studio 등)는 팝업의 **API 연결**에서 요청 코드(cURL, Python, JavaScript)와 API 키를 붙여 넣어 연결한다. `web/lib/custom.js`가 코드를 실행하지 않고 읽어 주소, 인증 헤더, 형식(OpenAI·Claude·Gemini 호환)을 얻는다. 연결 정보는 확장 저장소의 `customs`에, 키는 Keychain에 둔다. 연결한 업체는 번역, 2차 번역, Vision에 모두 고를 수 있으며, 전체 모델은 팝업을 열 때 서비스에서 하루 한 번 받는다. 추론은 가장 낮은 값부터 보내고, 거절되면 다음 값으로 다시 보낸다.

고른 번역 모델이 거절하거나 실패한 대사는 2차 번역 모델로 넘어간다. 직접 연결한 업체에서는 사용자가 고른 모델만 부르고, 요청 코드에 있던 모델로 저절로 넘어가지 않는다. 단, 모델이 `{"stop":"minor"}`로 답한 쪽(미성년자로 보이는 인물의 성적 내용)은 멈추고 어느 모델로도 넘기지 않는다. 이 동작은 바꾸지 않는다.

## 저장하는 것

- API 키: Keychain
- 번역한 글: IndexedDB(`web/lib/cache.js`). 이미지 해시와 설정이 같으면 API를 부르지 않는다. 이미지는 저장하지 않고, 개인정보 보호 브라우징에서는 남기지 않는다.
- 용어집(`glossary`), 오늘 쓴 비용(`spent`), 모델 목록(`catalogs`), 번역을 끈 주소(`excluded`): 확장 저장소

비용은 서비스가 알려 준 값을 먼저 쓰고, 없으면 토큰 수와 요금표로 계산한다. 하루 상한은 기기마다 따로 센다.

## 경량 모드

iPhone과 메모리 8GB 이하 Mac에서 자동으로 켜진다. 한 번에 한 쪽만 처리하고, 말풍선 밖은 단색이나 흐림으로 덮고, 두 쪽 넘게 떨어진 쪽의 지운 조각은 메모리에서 내린다. 저전력 모드이거나 기기가 뜨거우면 미리 처리하지 않는다. background가 종료되면 받은 대사는 두고 나머지만 이어서 번역한다. 쪽 읽기 시간과 앱 메모리는 팝업의 성능 항목에 나온다.
