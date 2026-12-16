# XuperProxy — transcoder HEVC → H.264 para el Roku

Servicio que recibe un stream H.265/HEVC del proveedor, lo transcodifica a H.264
con `ffmpeg` y lo sirve como HLS al canal de Roku (Noris TV / XuperTV parcheado).

```
Roku (canal parcheado)
      │  http://<IP_SERVIDOR>:8088/hls?src=<url real en base64url>
      ▼
XuperProxy (este server) ──► ffmpeg (libx264) ──► HLS H.264
      │
      ▼
Roku reproduce
```

## Archivos

| Archivo | Qué es |
|---|---|
| `xuper_proxy.py` | El servicio (lo que corre systemd). |
| `xuperproxy.service` | Unidad systemd endurecida. |

## Servicio

```bash
sudo cp xuperproxy.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now xuperproxy

systemctl status xuperproxy        # estado
systemctl restart xuperproxy       # reiniciar
journalctl -u xuperproxy -f        # log de systemd

curl -s http://127.0.0.1:8088/health
curl -s http://127.0.0.1:8088/status
```

- Arranca solo al encender (`enabled`).
- Se reinicia solo si se cae (`Restart=always`).
- **Máximo UNA sesión de ffmpeg**: cualquier proceso duplicado u huérfano se mata
  automáticamente (al arrancar, antes de cada lanzamiento y cada 10 s).
- Si `ffmpeg` muere en vivo, la siguiente petición de playlist lo relanza
  **continuando la numeración** de segmentos.
- Sirve segmentos desde disco aunque la sesión no esté en memoria (resistencia a
  reinicios).
- Sesión de vivo se cierra a los 3 min sin uso; VOD a la hora.

## Variables de entorno (en el unit)

| Variable | Valor por defecto | Para qué |
|---|---|---|
| `XUPER_PORT` | `8088` | Puerto HTTP. |
| `XUPER_DIR` | `/var/lib/xuperproxy` | Estado, logs y segmentos. |
| `XUPER_MAX` | `1` | Sesiones simultáneas de ffmpeg. |
| `XUPER_IDLE` | `180` | Segundos de inactividad antes de cerrar un vivo. |
| `XUPER_IDLE_VOD` | `3600` | Ídem para VOD. |

## Requisitos en el servidor

- `ffmpeg` 7.x con `libx264` (`ffmpeg -encoders | grep libx264`).
- Python 3.
- Red con salida a internet (el proxy hace de puente hacia el CDN del proveedor).

## Límites reales de este hardware

- CPU: Intel i3-5005U (2 núcleos), sin encoder por hardware usable en Debian 13.
- 720p: 1.2x–2.6x → cómodo.
- 1080p: cerca de 1x → puede tartamudear.
- Un stream a la vez (por diseño y por CPU).
