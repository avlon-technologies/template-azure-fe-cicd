# C1 — Context

Who and what uses the system, and what it depends on.

```mermaid
graph TB
    dev([Developer<br/>writes features])
    rc([Release coordinator<br/>promotes, approves])
    user([End user<br/>browser])

    subgraph sys[This system]
        spa[React SPA<br/>+ delivery pipeline]
    end

    gh[GitHub<br/>source, Actions, artifacts,<br/>attestations, environments]
    az[Azure App Service<br/>hosting + deployment slots]
    entra[Entra ID<br/>federated identity]
    api[(Backend API<br/>separate system)]
    idp[(Identity provider<br/>Okta / Entra)]
    chat[Chat webhook<br/>deploy alerts]

    dev -->|PR, push| spa
    rc -->|dispatch promotion,<br/>approve prod| spa
    user -->|HTTPS| spa
    spa --> gh
    spa --> az
    gh -->|OIDC token exchange| entra
    entra -->|scoped access| az
    spa -.->|XHR at runtime| api
    user -.->|login| idp
    spa -.->|on failure| chat
```

## Actors

| Actor | Interaction |
|---|---|
| **Developer** | Opens PRs into a milestone branch. Never deploys directly; a merge to the milestone branch is what reaches DEV. |
| **Release coordinator** | Dispatches `promote-staging.yml` and approves the production environment. The only two manual decisions in the system. |
| **End user** | Loads the SPA over HTTPS. Receives `runtime-config.js` for the environment they hit, and the identical application bundle regardless of environment. |

## External dependencies

| Dependency | Role | Failure mode |
|---|---|---|
| **GitHub** | Source, Actions, artifact store (packages, markers, SBOMs), attestation signing, environment protection rules | No deploys possible; the artifact store is also the rollback inventory |
| **Azure App Service** | Hosts the static bundle; deployment slots provide blue/green | Deploys fail; the running site is unaffected |
| **Entra ID** | Validates the GitHub OIDC token and issues scoped Azure access | Deploys fail closed — there is no stored credential to fall back to (unless the publish-profile fallback is configured) |
| **Backend API** | Called by the SPA at runtime; its base URL is runtime configuration, not a build input | The app loads; API calls fail. Deliberately decoupled — a backend URL change is a config change, not a rebuild |
| **Identity provider** | End-user authentication. Issuer and client ID are runtime configuration | Users cannot log in; deployment is unaffected |
| **Chat webhook** | Optional push notification for failed or cancelled deploys | Failures become visible only in the Actions tab |

## Boundaries

The backend API and the identity provider are **separate systems**. This template governs the frontend artifact and its delivery only. That separation is exactly what makes runtime configuration necessary: the same bundle must be able to talk to three different backends.
