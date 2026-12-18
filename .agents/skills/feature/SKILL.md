---
name: feature
description: >-
  Flujo simplificado para cambios rápidos, ajustes puntuales o correcciones en Bumpoelec que no ameritan una especificación formal SDD de gran escala.
---

# Skill: Feature Rápida

Utiliza este flujo cuando el usuario solicite un cambio puntual, ajuste de UI menor en Flutter, corrección rápida en Rust, refactorización pequeña o corrección de bugs evidentes en **Bumpoelec**.

---

## Procedimiento

1. **Comprensión**: Analiza el archivo afectado (`backend/`, `mobile/`, `data-pipeline/` o `infra/`) y la petición concreta del usuario.
2. **Impacto**: Verifica si el cambio afecta migraciones PostgreSQL/PostGIS, contratos de API, reglas H3/TTL, privacidad, monetización (AdMob/Play Billing) o el rendimiento del mapa.
3. **Implementación**: Realiza la modificación necesaria en el código respetando `docs/constitution.md` y `AGENTS.md`.
4. **Verificación** (en Windows PowerShell, según el módulo modificado):
   - **Backend Rust (`backend/`)**:
     - `cargo check --manifest-path backend/Cargo.toml --all-targets`
     - `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings`
     - `cargo test --manifest-path backend/Cargo.toml`
   - **Móvil Flutter (`mobile/`)**:
     - `Push-Location mobile; flutter analyze; flutter test; Pop-Location`
     - Si hubo cambios de dependencias o configuración Android: `Push-Location mobile; flutter build apk --debug; Pop-Location`
5. **Reporte**: Explica brevemente qué se modificó y confirma que la compilación, el linter y las pruebas están en verde.
6. **Sincronización con GitHub (Rama + PR)**:
   - Solicita aprobación rápida al usuario para publicar los cambios.
   - Asegura estar en una rama dedicada (`fix/<nombre>` o `feat/<nombre>`, nunca `main`).
   - Crea el commit siguiendo la convención (`fix: ...` o `feat: ...`).
   - Ejecuta `git push -u origin <rama>` y abre un Pull Request hacia `main`.
