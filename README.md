# Cloud Health API - Proyecto Cloud-Native CI/CD en AWS

API minimalista desplegada en **AWS App Runner** con pipeline de integración continua
vía **GitHub Actions**, desarrollada para la materia _Metodologías de Desarrollo en la Nube_.

---

## Arquitectura

```
GitHub (código fuente)
    │
    │  git push a main
    ▼
GitHub Actions (.github/workflows/deploy.yml)
    │
    ├─► docker build (multi-stage)
    ├─► docker push → AWS ECR
    └─► aws apprunner start-deployment
            │
            ▼
        AWS App Runner
            │
            ├─► Escalado automático (concurrency-based)
            ├─► Load balancing + HTTPS (TLS terminado por AWS)
            └─► Alta disponibilidad multi-AZ
```

---

## ¿Por qué AWS App Runner y no EC2?

| Concepto teórico        | Cómo App Runner lo implementa                                                                               |
|-------------------------|-------------------------------------------------------------------------------------------------------------|
| **Cloud-Native**         | App Runner abstrae el 100% del servidor. No se parchea SO, no se configura nginx, no se administra infra. Solo se entrega el contenedor. |
| **Escalabilidad**        | Escalamiento automático nativo basado en concurrencia de requests. EC2 requiere Auto Scaling Groups, Launch Templates, CloudWatch alarms. |
| **Alta disponibilidad**  | App Runner distribuye réplicas en múltiples AZs automáticamente. En EC2 hay que configurar ELB + subnets manualmente. |
| **Seguridad**            | TLS/HTTPS gestionado por AWS. Renovación de certificados automática.                                        |
| **Costo mínimo**         | Escala a cero cuando no hay tráfico. EC2 tiene costo fijo 24/7 aunque no lleguen requests.                  |

> **Frase para la defensa:** _"Elegimos App Runner porque permite demostrar los tres pilares cloud-native (contenedores, escalado automático, cero gestión de infraestructura) con un costo casi nulo para una app de baja demanda, alineándose con el principio de 'pagar solo por lo que se usa'."_

---

## Configuración paso a paso

### 0. Requisitos previos

- Cuenta de AWS con permisos de administrador
- Cuenta de GitHub
- [AWS CLI](https://aws.amazon.com/cli/) instalada localmente (solo para la configuración inicial)
- [Git](https://git-scm.com/) instalado

### 1. Crear el repositorio ECR

```bash
# Reemplaza 111122223333 por tu Account ID de AWS
aws ecr create-repository \
  --repository-name cloud-health-api \
  --region us-east-1 \
  --image-scanning-configuration scanOnPush=true
```

Anota el URI del repositorio (formato: `111122223333.dkr.ecr.us-east-1.amazonaws.com/cloud-health-api`).

### 2. Crear el rol IAM para GitHub Actions (OIDC)

Este es el paso más importante: permite que GitHub Actions se autentique en AWS sin claves de acceso hardcodeadas.

```bash
# 2a. Crear el identity provider OIDC (solo una vez por cuenta)
aws iam create-open-id-connect-provider \
  --url "https://token.actions.githubusercontent.com" \
  --client-id-list "sts.amazonaws.com" \
  --thumbprint-list "6938fd4d98bab03faadb97b34396831e3780aea1"

# 2b. Crear la política de permisos mínimos
aws iam create-policy \
  --policy-name GitHubActionsAppRunnerDeploy \
  --policy-document '{
    "Version": "2012-10-17",
    "Statement": [
      {
        "Effect": "Allow",
        "Action": ["ecr:GetAuthorizationToken"],
        "Resource": "*"
      },
      {
        "Effect": "Allow",
        "Action": [
          "ecr:BatchCheckLayerAvailability",
          "ecr:CompleteLayerUpload",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart"
        ],
        "Resource": "arn:aws:ecr:us-east-1:ACCOUNT_ID:repository/cloud-health-api"
      },
      {
        "Effect": "Allow",
        "Action": [
          "apprunner:StartDeployment",
          "apprunner:ListServices",
          "apprunner:DescribeService"
        ],
        "Resource": "*"
      }
    ]
  }'

# 2c. Crear el rol con confianza OIDC
aws iam create-role \
  --role-name GitHubActionsAppRunnerRole \
  --assume-role-policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Principal": {"Federated": "arn:aws:iam::ACCOUNT_ID:oidc-provider/token.actions.githubusercontent.com"},
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringLike": {"token.actions.githubusercontent.com:sub": "repo:TU_USUARIO/TU_REPO:*"}
      }
    }]
  }'

# 2d. Adjuntar la política al rol
aws iam attach-role-policy \
  --role-name GitHubActionsAppRunnerRole \
  --policy-arn arn:aws:iam::ACCOUNT_ID:policy/GitHubActionsAppRunnerDeploy
```

Sustituye `ACCOUNT_ID`, `TU_USUARIO` y `TU_REPO` por tus valores reales.

**Copia el ARN del rol** (formato: `arn:aws:iam::ACCOUNT_ID:role/GitHubActionsAppRunnerRole`). Lo necesitarás en el paso 4.

### 3. Crear el servicio en App Runner (solo una vez, manualmente)

```bash
# 3a. Crear el rol de ejecución para App Runner (permite leer de ECR)
aws iam create-role \
  --role-name AppRunnerECRAccessRole \
  --assume-role-policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Principal": {"Service": "build.apprunner.amazonaws.com"},
      "Action": "sts:AssumeRole"
    }]
  }'

aws iam attach-role-policy \
  --role-name AppRunnerECRAccessRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSAppRunnerServicePolicyForECRAccess

# 3b. Crear el servicio App Runner
aws apprunner create-service \
  --service-name cloud-health-api-service \
  --source-configuration '{
    "ImageRepository": {
      "ImageIdentifier": "ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com/cloud-health-api:latest",
      "ImageRepositoryType": "ECR",
      "ImageConfiguration": {
        "Port": "8080",
        "RuntimeEnvironmentVariables": {"NODE_ENV": "production"}
      }
    },
    "AuthenticationConfiguration": {
      "AccessRoleArn": "arn:aws:iam::ACCOUNT_ID:role/AppRunnerECRAccessRole"
    },
    "AutoDeploymentsEnabled": false
  }' \
  --instance-configuration '{"Cpu": "256", "Memory": "512"}' \
  --health-check-configuration '{"Protocol": "HTTP", "Path": "/health", "Interval": 5}' \
  --region us-east-1
```

> **Nota de costo:** La configuración de instancia `256 CPU / 512 MB` es la más económica (~$0.007/hora). App Runner escala a cero cuando no hay tráfico, por lo que el costo diario real será de centavos.

### 4. Configurar secrets en GitHub

En tu repositorio de GitHub: **Settings → Secrets and variables → Actions → New repository secret**

| Secret Name     | Value                                                              |
|-----------------|--------------------------------------------------------------------|
| `AWS_ROLE_ARN`  | `arn:aws:iam::ACCOUNT_ID:role/GitHubActionsAppRunnerRole` (paso 2) |

### 5. Subir el código a GitHub

```bash
git init
git add .
git commit -m "Proyecto inicial: API cloud-native con CI/CD a App Runner"
git remote add origin https://github.com/TU_USUARIO/TU_REPO.git
git push -u origin main
```

Al hacer push a `main`, el pipeline de GitHub Actions se dispara automáticamente y despliega en App Runner.

### 6. Verificar el despliegue

```bash
# Obtener la URL del servicio
aws apprunner describe-service \
  --service-arn $(aws apprunner list-services --region us-east-1 \
    --query "ServiceSummaryList[?ServiceName=='cloud-health-api-service'].ServiceArn" \
    --output text) \
  --region us-east-1 \
  --query "Service.ServiceUrl" --output text

# Probar el endpoint
curl https://<service-url>/
# Respuesta esperada:
# {"servicio":"cloud-health-api","estado":"activo","timestamp":"2026-06-17T...","uptime":"5s"}
```

---

## Estructura del proyecto

```
.
├── app.js                          # API Express (2 endpoints: / y /health)
├── package.json                    # Dependencias + script start
├── Dockerfile                      # Build multi-stage (builder → runner, usuario no-root)
├── .dockerignore                   # Excluye node_modules, .git, etc.
├── .github/
│   └── workflows/
│       └── deploy.yml              # Pipeline CI/CD completo
└── README.md                       # Esta guía
```

---

## Argumentos para la defensa oral

### Mapeo pipeline → conceptos teóricos

| Paso del pipeline                     | Qué demuestra                                                                      |
|---------------------------------------|------------------------------------------------------------------------------------|
| `on: push → branches: [main]`         | **Integración continua (CI):** cada commit a main dispara build y tests automáticos |
| `docker build (multi-stage)`          | **Contenerización:** imagen mínima, reproducible, inmutable entre entornos          |
| `docker push → ECR`                   | **Registro de artefactos:** ECR como source of truth de imágenes listas para deploy |
| `aws apprunner start-deployment`      | **Despliegue continuo (CD):** deploy automático sin intervención manual             |
| `aws-actions/configure-aws-credentials@v4` + OIDC | **Seguridad cloud-native:** sin secretos long-lived, autenticación federada |
| Escalado automático de App Runner     | **Elasticidad:** la app crece/encoge réplicas según demanda sin intervención        |
| Health check `/health` cada 5s        | **Alta disponibilidad:** App Runner reemplaza instancias fallidas automáticamente   |
| Multi-AZ automático en App Runner     | **Tolerancia a fallos:** si una AZ cae, el tráfico se redirige a réplicas sanas    |

### Preguntas frecuentes del tribunal (y cómo responder)

**"¿Por qué no usaste EC2 o ECS?"**
- EC2 requiere administrar SO, parches, capacity planning y Auto Scaling Groups manuales. App Runner automatiza todo eso, alineándose con el espíritu cloud-native de la materia: pagar por valor de negocio, no por infraestructura.

**"¿Qué pasa si la app tiene un pico de tráfico?"**
- App Runner escala horizontalmente agregando réplicas según la concurrencia configurada (por defecto 100 requests concurrentes por instancia). Si el pico baja, destruye réplicas sobrantes automáticamente.

**"¿Cómo garantizás la seguridad del pipeline?"**
- Usamos OIDC (OpenID Connect) en lugar de claves de acceso IAM estáticas. GitHub obtiene un token temporal de AWS por cada ejecución del workflow. Principio de menor privilegio: el rol IAM solo tiene permisos para ECR + App Runner.

**"¿Cómo asegurás que la imagen es confiable?"**
- ECR tiene escaneo de vulnerabilidades activado (`scanOnPush: true`). La imagen final se construye desde `node:18-alpine` (oficial y verificada). Usamos usuario no-root (`appuser`) en el contenedor.

---

## Anexo: URLs del entregable desplegado

| Recurso       | URL                                                                 |
|---------------|---------------------------------------------------------------------|
| API endpoint  | `https://<id>.awsapprunner.com/` (obtenido de `describe-service`)  |
| Health check  | `https://<id>.awsapprunner.com/health`                              |
| ECR           | `https://console.aws.amazon.com/ecr/repositories/cloud-health-api`  |
| App Runner    | `https://console.aws.amazon.com/apprunner/services/cloud-health-api-service` |

---

## Costos estimados para la demo

| Servicio        | Costo estimado (tráfico bajo)   |
|-----------------|---------------------------------|
| App Runner      | ~$0.007/hora de uso activo → centavos/día con escala a cero |
| ECR             | $0.10/GB-mes → ~$0.01 total para una imagen de ~50 MB      |
| GitHub Actions  | Gratis (2,000 min/mes en plan free)                         |
| **Total**       | **Menos de $1 para toda la demostración**                   |

---

_Proyecto desarrollado para la materia "Metodologías de Desarrollo en la Nube"._
#   M e t o d o l o g - a - d e - d e s a r r o l l o - e n - l a - n u b e  
 