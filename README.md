# iPhone Cam

Usa tu iPhone como webcam en Linux (v4l2loopback), en HD, gratis y sin marca de agua.

> En construcción. Instrucciones completas de instalación (Linux + LiveContainer) en la fase 4.

## Estructura

- `ios/` — app SwiftUI. El proyecto de Xcode se genera con [XcodeGen](https://github.com/yonaskolb/XcodeGen) a partir de `ios/project.yml`.
- `linux/` — scripts del receptor (iproxy + ffmpeg → `/dev/video11`).
- `.github/workflows/` — compila el `.ipa` sin firmar en GitHub Actions.

## Descargar el .ipa

- Cada push a `main`: pestaña **Actions** → última ejecución → artifact `iPhoneCam-ipa`.
- Cada tag `v*`: pestaña **Releases**.
