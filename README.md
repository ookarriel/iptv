# IPTV — Roku HEVC/H.265 → H.264 (Noris TV / XuperTV)

Respaldo completo del canal de Roku parcheado + el proxy que transcodifica
HEVC/H.265 a H.264 en un servidor Debian, para poder reproducir en un Roku que
**no** decodifica HEVC (p. ej. Streaming Stick `3840RW`, 1080p).

```
Roku (canal parcheado)          Servidor Debian (XuperProxy)
      │  /hls?src=<url real b64>        │
      ├───────────────────────────────►│ ffmpeg (libx264) ──► HLS H.264
      │◄─────────────── segmentos .ts ──┤
```

## Estructura del repo

| Ruta | Qué es |
|---|---|
| `channel/` | Árbol de fuentes del canal **ya parcheado** (BrightScript/SceneGraph, build 1093). Editable. |
| `packages/Noris-v6.0-patched-v1093.zip` | Canal parcheado listo para sideload (build 1093). |
| `packages/Noris-v6.0-original.zip` | Canal original sin tocar (para volver atrás). |
| `server/xuper_proxy.py` | El proxy transcodificador (lo que corre systemd). |
| `server/xuperproxy.service` | Unidad systemd endurecida. |
| `server/README.md` | Detalle de despliegue del proxy en el servidor. |
| `tools/` | Utilidades de desarrollo (consola del Roku, etc.). |

## Los parches del canal

1. `channel/source/d29a3.brs` → `TranscodeProxy()` devuelve la IP:puerto del proxy
   (ej. `"192.168.1.87:8088"`). Vacío (`""`) = desactivado.
2. `channel/components/5ac93.brs` → `PlayUrl()` envuelve **toda** URL de video en
   `http://<proxy>/hls?src=<b64url>&h=<b64url>[&vod=1][&start=SS]`.
   Se usa Base64 URL-safe porque el `EncodeUrl()` original está roto (llama a
   `.Upper()`, que no existe en BrightScript).
3. `channel/source/a7f19.brs` → `Api_OpTask()` redirige las llamadas a la API
   del proveedor por `http://<proxy>/api/...` (el proxy las reenvía a
   `https://eajmnp.hcgv1dt8.com/api/portalCore`). Así el Roku queda inmune al
   DNS del ISP, que envenena/bloquea ese dominio (el servidor usa DNS de
   Tailscale y resuelve bien).
3. VOD: el proxy transcodifica en modo VOD (`-hls_list_size 0`, segmentos que
   crecen) y, al terminar la transcodificación, la playlist recibe
   `#EXT-X-ENDLIST`.

## Interfaz "Netflix viejo" (build 1086+)

Rediseño para personas mayores, inspirado en el Netflix clásico (negro/rojo,
plano, sin brillos ni cristal):

- Barra lateral fija de 300 px con solo 4 entradas: **TV en vivo**,
  **Favoritos**, **Buscador** y **Configuración**.
- Foco rojo (`0xE50914FF`) con anillo blanco, fuentes grandes y tarjetas
  grises planas.
- Teclado en pantalla grande y personalizado para el buscador.
- Paleta plana en `channel/source/b540f.brs` y `channel/components/HomeScreen.xml`.

## Reanudar reproducción (build 1087+)

El reproductor guarda en qué minuto quedó cada película o capítulo
(`roRegistrySection "jglcustoms"`, clave `pos_<id del contenido>`) y al volver
a abrirlo:

- Si el VOD es un archivo directo (`.mp4`/`.ts`/`.mkv`), el canal pide al proxy
  `&start=<segundo>` y la transcodificación arranca desde ese punto
  (el cronómetro y los subtítulos muestran el tiempo real gracias a `vodBase`).
- Si es `.m3u8`/`.mpd`, se intenta seek nativo dentro de lo ya transcodificado.
- Se guarda cada ~12 s y al detener el video; se borra al llegar al final
  (a menos de 40 s del cierre).

## Instalar el canal parcheado en el Roku

Requiere **modo desarrollador** activado en el Roku (Ajustes → Sistema → Modo
desarrollador) y la contraseña que hayas definido.

```bash
curl -s --digest -u rokudev:<CLAVE_ROKU> \
  -F "mysubmit=Install" \
  -F "archive=@packages/Noris-v6.0-patched-v1093.zip;type=application/zip" \
  http://<IP_ROKU>/plugin_install
```

## Volver atrás

Reinstalar `packages/Noris-v6.0-original.zip`, o editar
`channel/source/d29a3.brs` para que `TranscodeProxy()` devuelva `""`, recompilar
y sideloadear.

## Servidor (proxy)

Ver `server/README.md`. Resumen:

```bash
sudo cp server/xuperproxy.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now xuperproxy
curl -s http://127.0.0.1:8088/health
```

## Límites reales del hardware

- CPU de referencia: Intel i3-5005U (2 núcleos), sin encoder H.264 por hardware
  usable en Debian 13 → se usa `libx264`.
- 720p: 1.2x–2.6x → cómodo.
- 1080p: cerca de 1x → puede tartamudear.
- Un stream a la vez.
- El servidor debe quedar encendido (IP estática recomendada).

## Nota sobre secretos

Este repo **no** incluye contraseñas SSH, tokens del proveedor ni credenciales del
Roku. Las IPs (`192.168.x.x`) son ejemplos de LAN.
