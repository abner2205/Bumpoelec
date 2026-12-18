---
name: sdd
description: >-
  Metodología Spec-Driven Development (SDD) para el desarrollo estructurado de funcionalidades en Bumpoelec mediante especificación formal, clarificación de QA, planificación incremental e implementación validada tarea por tarea.
---

# Skill: Spec-Driven Development (SDD)

Esta habilidad guía el proceso formal de desarrollo de características en **Bumpoelec** (Flutter + MapLibre Native y Rust Axum/SQLx/h3o + PostgreSQL/PostGIS) para evitar ambigüedades y retrabajos.

---

## 1. El Flujo SDD

```text
[Petición Usuario]
        │
        ▼
   Fase 1: Spec (Planner)
        │
        ▼
   Fase 2: Clarificación (Reviewer QA) ──► Aprobación del Usuario
        │
        ▼
   Fase 3: Plan y Tareas (Planner) ──────► Aprobación del Usuario
        │
        ▼
   Fase 4: Implementación (Implementer: T1, T2...) ──► Pruebas en verde
        │
        ▼
   Fase 5: Validación RF por RF (Reviewer) ──► VEREDICTO: APROBADO
        │
        ▼
   Fase 6: Cierre, Memoria y PR en GitHub (Coordinator)
        │     - Actualizar MEMORY.md en rama feat/NNN-nombre
        │     - Git commit (convención feat/fix)
        │     - git push -u origin feat/NNN-nombre + abrir PR a main
        ▼
   [Pull Request Listo para Revisión en GitHub]
```

---

## 2. Requisitos Funcionales en Sintaxis EARS

Cada Requisito Funcional (**RF-01**, **RF-02**, etc.) en `spec.md` debe redactarse usando la sintaxis **EARS** (*Easy Approach to Requirements Syntax*):

- **Requisito Ubicuo** (siempre activo):
  `El sistema DEBERÁ <respuesta del sistema>.`
- **Requisito Guiado por Evento**:
  `CUANDO <evento disparador>, el sistema DEBERÁ <respuesta del sistema>.`
- **Requisito Guiado por Estado**:
  `MIENTRAS <estado específico>, el sistema DEBERÁ <respuesta del sistema>.`
- **Comportamiento No Deseado / Error**:
  `SI <condición de error/excepción>, ENTONCES el sistema DEBERÁ <respuesta de recuperación>.`
- **Característica Opcional**:
  `DONDE <característica opcional esté habilitada>, el sistema DEBERÁ <respuesta>.`

---

## 3. Plantillas de Archivos

### A. Plantilla `specs/NNN-nombre/spec.md`
```markdown
# Especificación: NNN - [Nombre de la Funcionalidad]

**Estado:** Borrador | En Revisión | Aprobado
**Fecha:** AAAA-MM-DD

## 1. Propósito y Contexto
- **Qué**: Descripción funcional de la característica.
- **Por qué**: Problema u oportunidad que resuelve para usuarios en Venezuela.

## 2. Requisitos Funcionales (EARS)
- **RF-01**: CUANDO [evento], el sistema DEBERÁ [acción].
- **RF-02**: MIENTRAS [estado], el sistema DEBERÁ [acción].
- **RF-03**: SI [error], ENTONCES el sistema DEBERÁ [recuperación].

## 3. Casos Límite y Restricciones
- Concurrencia o picos simultáneos durante apagones masivos.
- Coordenadas fuera de Venezuela, timestamps inválidos/futuros, valores nulos o duplicados.
- Comportamiento ante baja conectividad móvil, fallos de red, disco o persistencia.
- Privacidad (no exponer GPS exacto) y cumplimiento de Google Play / AdMob cuando aplique.

## 4. Criterios de Aceptación
- [ ] Criterio 1
- [ ] Criterio 2
```

### B. Plantilla `specs/NNN-nombre/plan.md`
```markdown
# Plan de Implementación: NNN - [Nombre de la Funcionalidad]

**Spec de referencia:** `specs/NNN-nombre/spec.md`

## 1. Arquitectura y Componentes Afectados
- Dominio / Modelos (`backend/src/domain/`, `mobile/lib/features/...`):
- Persistencia / Geoespacial (`backend/migrations/`, `backend/src/infrastructure/`):
- Lógica / Casos de Uso (`backend/src/application/`, `data-pipeline/`):
- API / Servidor (`backend/src/api/`):
- Interfaz Móvil / Mapa (`mobile/lib/features/`, `mobile/lib/core/`):

## 2. Decisiones Técnicas y Alternativas Descartadas
- **Decisión 1**: [Explicación y por qué se descartó la alternativa X]

## 3. Estrategia de Pruebas
- Pruebas automatizadas en `backend/tests/` (`cargo test --manifest-path backend/Cargo.toml`):
- Pruebas automatizadas en `mobile/test/` (`Push-Location mobile; flutter test; Pop-Location`):
- Verificación manual (emulador Android / dispositivo vía `adb` o servidor local):

## 4. Matriz de Cobertura de RF
- RF-01 -> Componentes / Métodos / Tests que lo cubren.
- RF-02 -> Componentes / Métodos / Tests que lo cubren.
```

### C. Plantilla `specs/NNN-nombre/tasks.md`
```markdown
# Tareas de Implementación: NNN - [Nombre de la Funcionalidad]

**Plan:** `specs/NNN-nombre/plan.md`

- [ ] **T1: [Nombre de la tarea]**
  - **RF Asociados:** RF-01
  - **Perfil sugerido:** `flash` | `pro` *(según complejidad)*
  - **Archivos:** `backend/src/...` o `mobile/lib/...`
  - **Hecho cuando:** `cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings` y `cargo test --manifest-path backend/Cargo.toml` (o `flutter analyze` y `flutter test` en `mobile/`) pasan en verde cubriendo `TestXYZ`.

- [ ] **T2: [Nombre de la tarea]**
  - **RF Asociados:** RF-02
  - **Perfil sugerido:** `flash` | `pro`
  - **Archivos:** `Ruta/Al/Archivo`
  - **Hecho cuando:** [Criterio objetivo y comprobable].
```
