# Grañipa

App de Mac que graba reuniones sin meter ningún bot en la llamada, las transcribe en el propio Mac y saca notas y tareas. El código es público.

- **Al abrir la app, aunque la acabes de compilar, abre las reuniones de verdad de ese Mac.** Para verla con datos inventados: `./Scripts/v2-fixture.sh --build shell`. Se abre con otro identificador: sus ajustes quedan aparte y se borran al cerrar.
- **Lo que se promete a quien la usa**: sin cuentas ni seguimiento, y el micrófono de una reunión nunca sale del Mac. Las notas y las preguntas usan los programas que cada uno ya paga (`claude`, `codex`, `gemini`, `grok`), nunca claves de API.
- Los textos de la app van en inglés.
- Prueba con `swift test --no-parallel`; en paralelo, algunas pruebas han fallado solo por tiempos.
- Si tocas `Scripts/bundle.sh`, pasa también `python3 Tests/Shell/test_bundle_signing.py`: GitHub no la ejecuta.
- `Scripts/bundle.sh` necesita el certificado Developer ID del equipo y sin él falla a propósito: con otra firma, macOS retira los permisos de audio en cada compilación.
- **Fusionar en `main` no publica nada.** Al publicar una versión en GitHub, se ofrece sola a todos los que tienen la app: `docs/RELEASING.md`.

Normas del código y cómo se reparte: `CONTRIBUTING.md`.
