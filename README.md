# iPhone Cam

Usa tu iPhone como webcam en Linux: hasta 1080p a 30 fps, por USB o Wi‑Fi, gratis y sin marca de agua. Funciona en Meet, Zoom, OBS y cualquier programa que use una webcam.

- **En el iPhone:** una app captura la cámara, la comprime en H.264 por hardware y la envía a la PC.
- **En Linux:** un receptor publica el video como una webcam llamada «iPhone Cam» (`/dev/video11`).

## Requisitos

- iPhone con iOS 17 o posterior.
- Ubuntu 24.04, Zorin OS 18 o un derivado con `apt`.
- Para instalar la app sin Mac ni cuenta de pago: [LiveContainer](https://github.com/LiveContainer/LiveContainer) con SideStore ([guía de instalación](https://livecontainer.github.io/docs/installation)).

## Instalación

### 1. En la PC

```bash
git clone https://github.com/jefer30039/iphone-cam.git
cd iphone-cam
./linux/install.sh
```

No lo ejecutes con `sudo`: el instalador pide la contraseña solo si falta algo. Instala los paquetes necesarios, configura la cámara virtual y agrega **iPhone Cam** al menú de aplicaciones.

### 2. En el iPhone

1. Descarga `iPhoneCam.ipa` de la [última versión](https://github.com/jefer30039/iphone-cam/releases/latest), en la sección *Assets*. Para probar cambios aún no publicados: pestaña **Actions** → la última ejecución en verde → artifact `iPhoneCam-ipa` (pide iniciar sesión en GitHub y se descarga como `.zip`, con el `.ipa` dentro).
2. Pásalo al iPhone, por ejemplo con Google Drive, y guárdalo en **Archivos**.
3. Abre LiveContainer, toca **+** arriba a la derecha y elige el `.ipa`.
4. Abre iPhone Cam desde LiveContainer y acepta los permisos de cámara y de red local. iOS los pide a nombre de LiveContainer.

Para actualizar, repite los pasos con el `.ipa` nuevo y reemplaza el anterior.

## Uso

1. En el iPhone, abre iPhone Cam, ponlo en horizontal y toca **Transmitir**.
2. En la PC, abre **iPhone Cam** desde el menú de aplicaciones.
3. En Meet, Zoom u otro programa, elige la cámara **iPhone Cam**. Si ya estaba abierto, recarga la página o reinícialo.

La ventana muestra una vista previa de lo que ven los demás; se puede apagar con el interruptor **Vista previa**. Cerrar la ventana apaga la cámara. La app debe quedar visible en el iPhone: iOS corta la cámara si pasa a segundo plano o se bloquea la pantalla.

**Por USB:** conecta el cable, desbloquea el iPhone y toca **Confiar** la primera vez.
**Por Wi‑Fi:** el iPhone y la PC deben estar en la misma red. La PC encuentra el iPhone sola.

### Controles

Desde la app o desde la ventana de la PC puedes cambiar de lente (incluida la frontal), resolución, zoom, exposición, bloqueo de enfoque y linterna. En el iPhone, además, toca la imagen para enfocar y pellizca para hacer zoom.

Si el iPhone se calienta mucho, baja solo a 720p y vuelve a 1080p cuando se enfría.

### Desde la terminal

```bash
iphone-cam                      # USB
iphone-cam --wifi               # Wi‑Fi, busca el iPhone en la red
iphone-cam --wifi 192.168.1.50  # Wi‑Fi, con la IP que muestra la app
iphone-cam --auto               # USB si está conectado; si no, Wi‑Fi
iphone-cam --help
```

## Problemas frecuentes

- **«iPhone Cam» no aparece en Meet o Chrome:** la cámara solo se ofrece mientras hay video. Espera a que la ventana diga «Transmitiendo» y recarga la página.
- **No encuentra el iPhone por Wi‑Fi:** revisa que ambos estén en la misma red y que LiveContainer tenga permiso en Ajustes › Privacidad y seguridad › Red local. Las redes de invitados suelen bloquear la conexión entre dispositivos; usa el cable.
- **No detecta el iPhone por USB:** usa un cable de datos, desbloquea el teléfono y vuelve a conectarlo.
- **`/dev/video11` no existe:** cierra las otras cámaras virtuales y ejecuta `sudo modprobe -r v4l2loopback && sudo modprobe v4l2loopback`.
- **Error 403 al instalar paquetes:** el servidor espejo de Ubuntu está fallando. Elige «Servidor principal» en Software y actualizaciones, y vuelve a ejecutar el instalador.

## Privacidad

El video va directo del iPhone a la PC, sin pasar por internet. No está cifrado ni pide contraseña: mientras transmites, cualquiera en tu misma red Wi‑Fi podría verlo o cambiar los controles. En redes que no sean de confianza, usa el cable y apaga el Wi‑Fi del iPhone.

## Desinstalar

```bash
./linux/install.sh --uninstall
sudo rm /etc/modprobe.d/v4l2loopback.conf /etc/modules-load.d/v4l2loopback.conf
```

Omite la segunda línea si usas otras cámaras virtuales.

## Desarrollo

- `ios/`: app SwiftUI. El proyecto de Xcode se genera con [XcodeGen](https://github.com/yonaskolb/XcodeGen) a partir de `ios/project.yml`.
- `linux/`: receptor (`iphone-cam`), ventana (`iphone-cam-gui`) e instalador.
- `linux/fake-iphone.sh`: simula el iPhone para probar el receptor sin teléfono.
- `.github/workflows/build.yml`: en cada push a `main` corre los tests y compila el `.ipa` sin firmar. Los tags `v*` además lo publican en **Releases**.

La app escucha en dos puertos TCP mientras transmite:

| Puerto | Contenido |
| --- | --- |
| 5000 | Video H.264 (Annex B), un cliente a la vez |
| 5001 | Control: un objeto JSON por línea |

Al conectarse al puerto 5001, el iPhone manda su estado y lo repite con cada cambio. Para cambiar algo se envían solo los campos deseados:

```json
{"lens": "front", "zoom": 1.5, "exposure": 0.5, "torch": false, "locked": true, "resolution": "720p"}
```

`lens` puede ser `ultrawide`, `wide`, `tele` o `front`, según el modelo.
