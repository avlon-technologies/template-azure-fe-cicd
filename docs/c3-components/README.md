# C3 — Components

The major building blocks inside each container.

## The delivery pipeline

```mermaid
graph TB
    subgraph build[_build.yml — the only build]
        B1[install<br/>--frozen-lockfile] --> B2[lint] --> B3[typecheck] --> B4[test]
        B4 --> B5[vite build] --> B6[write build-info.js]
        B6 --> B7[verify environment-agnostic]
        B7 --> B8[SHA256SUMS] --> B9[attest manifest] --> B10[SBOM] --> B11[upload + .label marker]
    end
    subgraph pkg[_package.yml — seal]
        P1[download dist] --> P2[verify manifest] --> P3[write metadata.json]
        P3 --> P4[reproducible tar.gz] --> P5[attest archive] --> P6[upload + .sha256 marker]
    end
    subgraph dep[_deploy.yml — verify then ship]
        D1[download from<br/>producing run] --> D2[verify sha256]
        D2 --> D3[verify attestation] --> D4[unseal + verify manifest]
        D4 --> D5[validate metadata] --> D6[OIDC login]
        D6 --> D7[apply runtime config<br/>+ prove 1 file changed]
        D7 --> D8[deploy] --> D9[smoke test]
        D9 --> D10[swap] --> D11[smoke test live]
        D11 --> D12[summary + tag]
    end
    build --> pkg --> dep
```

### Component responsibilities

| Component | Responsibility | Key property |
|---|---|---|
| `_build.yml` | Compile and test **once** | Refuses to emit an environment-specific artifact |
| `_package.yml` | Seal the tested output | Reproducible archive → a digest that means something |
| `_deploy.yml` | Verify, configure, ship, verify again | Four integrity gates before any Azure call |
| `on-pr.yml` | Gate every PR | Also lints workflows and runs the script suites — the pipeline tests itself |
| `on-milestone.yml` | Milestone → DEV | The only entry point that builds |
| `promote-staging.yml` | DEV bytes → STG | **Contains no build job** — rebuilding is structurally impossible |
| `on-main.yml` | Milestone → PROD | Four gates; every failure is a hard stop |
| `reconcile-releases.yml` | Catch superseded prod runs | The failure nobody would otherwise notice |

## The security controls

```mermaid
graph LR
    subgraph scripts[.github/scripts/]
        FVA[find-verified-artifact.sh<br/>who produced this,<br/>from what commit,<br/>on what branch?]
        MK[run-markers.sh<br/>read values from<br/>artifact names]
        VA[verify-artifact.sh<br/>digest, manifest,<br/>metadata, config overlay]
        SM[smoke-test.sh<br/>is the RIGHT build<br/>actually serving?]
    end
    PS[promote-staging.yml] --> FVA & MK
    MAIN[on-main.yml] --> FVA & MK
    DEP[_deploy.yml] --> VA & SM
```

Each is sourced by workflow steps and covered by its own `*.test.sh` suite (187 assertions in total), because a security control nobody tests is a security control nobody can change safely.

| Control | Attack it stops |
|---|---|
| `find_verified_artifact` | A forged artifact — names like `webapp-<sha>` can be uploaded by *any* workflow in the repo |
| branch-prefix assertion | A package built off a non-milestone branch reaching production |
| `verify_package_digest` | A swapped archive between upload and deploy |
| `gh attestation verify` | An archive this repo's `_package.yml` never produced |
| `verify_manifest` | A tampered file *inside* an otherwise correct archive |
| `validate_metadata` | A correctly-named package carrying a different build |
| single-file assertion | Deploy-time injection under cover of runtime configuration |
| ancestry check | Shipping code that was never merged to `main` |
| `build/stg/*` tag | Shipping a build staging never validated |
| smoke test | A deploy that "succeeded" but didn't take effect |

## The application

```mermaid
graph TB
    HTML[index.html] -->|classic script, runs first| RC[runtime-config.js<br/>window.__RUNTIME_CONFIG__]
    HTML -->|classic script| BI[build-info.js<br/>window.__BUILD_INFO__]
    HTML -->|module, deferred| MAIN[main.tsx]
    MAIN --> APP[App.tsx]
    APP --> ABOUT[AboutPanel]
    ABOUT --> ENVMOD[lib/env<br/>Zod schema + merge]
    ABOUT --> BIMOD[lib/build-info]
    ENVMOD -.reads.-> RC
    BIMOD -.reads.-> BI
    SMOKE[smoke-test.sh] -.asserts over HTTP.-> BI
```

Two components carry the pipeline's contracts:

- **`lib/env`** — the *only* place configuration enters the app. One Zod parse of `{...import.meta.env, ...window.__RUNTIME_CONFIG__}`. Runtime wins; unknown keys are ignored; an invalid value fails loudly naming `RUNTIME_CONFIG_JSON`.
- **`lib/build-info`** — reads the stamped identity, degrading to `"unknown"` rather than throwing. A white screen would hide the very problem the smoke test exists to surface.

`AboutPanel` renders both, so the browser and the deploy summary can be compared directly.
