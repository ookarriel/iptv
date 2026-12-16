# tools

Utilidades de desarrollo (no necesarias para que funcione el canal).

| Archivo | Qué hace |
|---|---|
| `rokuconsole.py` | Captura la consola de depuración del Roku (puerto 8085) para depurar el canal. |

## Consola del Roku

1. Activa el modo desarrollador en el Roku.
2. Ajusta la IP del Roku en el script si hace falta.
3. Ejecuta:

```bash
python3 rokuconsole.py
```

Verás los `print` del canal en vivo (útil para depurar BrightScript).
