// Pipeline de SpotIt (Jenkins Multibranch Pipeline). Ver docs/despliegue.md.
//
// - develop, test, main y ramas de trabajo: solo CI (linters, pruebas y build de imágenes).
// - prod: CI y además despliegue en esta misma EC2 con infra/ec2/desplegar.sh.
// - Se dispara con el webhook de GitHub: http://IP_PUBLICA:8080/github-webhook/ (push).
//
// Jenkins está instalado en la EC2 con apt (no en contenedor) y el usuario jenkins está en
// el grupo docker. Todo corre en contenedores: no hace falta Python ni Node en el servidor.
// El compose de CI usa solo docker-compose.yml (sin el override), un proyecto por build y no
// publica ningún puerto en el host (Jenkins ocupa el 8080). Playwright no corre aquí: se
// ejecuta en local (ver README).

pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        timeout(time: 45, unit: 'MINUTES')
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    environment {
        // Proyecto de Compose propio de este build: redes, volúmenes y contenedores aparte.
        CI_PROYECTO = "spotit-ci-${env.BUILD_NUMBER}"
        COMPOSE_CI = "docker compose -p spotit-ci-${env.BUILD_NUMBER} -f docker-compose.yml"
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    env.ETIQUETA = sh(script: 'git rev-parse --short HEAD', returnStdout: true).trim()
                }
                echo "Rama ${env.BRANCH_NAME}, commit ${env.ETIQUETA}"
            }
        }

        stage('Backend: linters y pruebas') {
            steps {
                // .env de CI con valores de prueba generados aquí: no son secretos y no se versiona.
                sh '''
                    umask 077
                    CLAVE_DB="ci-$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \\n')"
                    cat > .env <<EOF
SECRET_KEY=ci-$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \\n')
DEBUG=False
ALLOWED_HOSTS=localhost,127.0.0.1
CSRF_TRUSTED_ORIGINS=http://localhost
POSTGRES_USER=spotit
POSTGRES_PASSWORD=${CLAVE_DB}
POSTGRES_DB=spotit
DATABASE_URL=postgres://spotit:${CLAVE_DB}@basedatos:5432/spotit
EOF
                '''
                // ruff en un contenedor de Python, con el usuario de Jenkins para no dejar
                // archivos de root en el workspace.
                sh '''
                    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
                        -v "$PWD/backend:/src" -w /src python:3.13-slim \
                        sh -c 'pip install -q --no-cache-dir --user -r requirements-dev.txt \
                               && python -m ruff check . && python -m ruff format --check .'
                '''
                // manage.py test dentro del contenedor del backend; arranca solo la base (sin puertos).
                sh '$COMPOSE_CI build backend'
                sh '$COMPOSE_CI run --rm backend python manage.py test --noinput'
            }
        }

        stage('Frontend: linters y pruebas') {
            steps {
                // --maxWorkers=2: con un worker por núcleo, en instancias pequeñas algunos no
                // arrancan a tiempo («Timeout waiting for worker») y vitest se salta archivos.
                sh '''
                    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e CI=true \
                        -v "$PWD/frontend:/app" -w /app node:22-slim \
                        sh -c 'npm ci --no-audit --no-fund && npx oxlint && npm run typecheck && npx vitest run --maxWorkers=2'
                '''
            }
        }

        stage('Build de imágenes') {
            steps {
                sh 'docker build -t spotit-backend:$ETIQUETA backend'
                sh 'docker build -t spotit-frontend:$ETIQUETA frontend'
            }
        }

        stage('Despliegue') {
            when { branch 'prod' }
            steps {
                // Por defecto el .env de producción vive en el servidor (/opt/spotit/.env, 600).
                // Alternativa (credencial «Secret file» de Jenkins con id spotit-env-prod):
                //   withCredentials([file(credentialsId: 'spotit-env-prod', variable: 'ENV_PROD')]) {
                //       sh 'install -m 600 "$ENV_PROD" /opt/spotit/.env'
                //   }
                // Se ejecuta la copia del script de este build (la de la rama prod), que a su
                // vez actualiza /opt/spotit y levanta el compose base.
                sh 'bash infra/ec2/desplegar.sh'
            }
        }
    }

    post {
        always {
            sh '$COMPOSE_CI down -v --remove-orphans || true'
            sh 'rm -f .env'
            sh 'docker image rm spotit-backend:$ETIQUETA spotit-frontend:$ETIQUETA 2>/dev/null || true'
        }
        success {
            echo "OK: ${env.BRANCH_NAME} ${env.ETIQUETA}"
        }
        failure {
            echo "Falló ${env.BRANCH_NAME} ${env.ETIQUETA}: revisa la etapa en rojo."
        }
    }
}
