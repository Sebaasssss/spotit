// Pipeline de SpotIt (Jenkins Multibranch Pipeline). Ver docs/despliegue.md §5.
//
// Flujo de ramas: main (subida inicial, no se toca) → develop →PR→ test →PR→ prod.
// - develop y los PR: solo CI (linters, pruebas y build de imágenes).
// - test: CI y despliegue del entorno de pruebas  (proyecto spotit-test, credencial spotit-env-test).
// - prod: CI y despliegue de producción           (proyecto spotit-prod, credencial spotit-env-prod).
// - main no se construye: el job solo descubre develop, test, prod y PR-* (filtro del job).
// Se dispara con el webhook de GitHub (/github-webhook/, evento push y pull request).
//
// Credenciales de Jenkins (nada de esto vive en el repo ni en el servidor):
// - github-spotit    Username with password: usuario de GitHub + token fine-grained de solo
//                    lectura (lo usa la fuente de ramas del job, no este archivo).
// - spotit-env-test  Secret file: el .env del entorno de pruebas.
// - spotit-env-prod  Secret file: el .env de producción.
//
// Jenkins está instalado en la EC2 con apt (no en contenedor) y el usuario jenkins está en
// el grupo docker. Todo corre en contenedores: no hace falta Python ni Node en el servidor.
// El compose de CI usa solo docker-compose.yml (sin el override), un proyecto por build y no
// publica ningún puerto en el host. Playwright no corre aquí: se ejecuta en local (ver README).

// Copia el .env del entorno desde su credencial, despliega y lo borra pase lo que pase.
// El nombre de la variable va entre comillas simples: Groovy no interpola el secreto.
def desplegar(String entorno, String credencial) {
    withCredentials([file(credentialsId: credencial, variable: 'ENV_ENTORNO')]) {
        try {
            sh 'install -m 600 "$ENV_ENTORNO" .env'
            sh "bash infra/ec2/desplegar.sh ${entorno}"
        } finally {
            sh 'rm -f .env'
        }
    }
}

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
DB_SHARED_BUFFERS=32MB
DB_MAX_CONNECTIONS=30
DB_MEM=256m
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
            post {
                // Aquí y no al final: el despliegue reemplaza el .env de CI, y sin él Compose
                // no puede interpolar el archivo para bajar este proyecto.
                always {
                    sh '$COMPOSE_CI down -v --remove-orphans --rmi local || true'
                }
            }
        }

        stage('Frontend: linters y pruebas') {
            steps {
                // --maxWorkers=2: con un worker por núcleo, en instancias pequeñas algunos no
                // arrancan a tiempo («Timeout waiting for worker») y vitest se salta archivos.
                // Se monta el repo completo (no solo frontend/): una prueba lee la lista de iconos
                // compartida con el backend (backend/reports/iconos_categorias.json).
                sh '''
                    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e CI=true \
                        -v "$PWD:/repo" -w /repo/frontend node:22-slim \
                        sh -c 'npm ci --no-audit --no-fund && npx oxlint && npm run typecheck && npx vitest run --maxWorkers=2'
                '''
            }
        }

        // En test y prod las imágenes las construye el despliegue: construirlas aquí también
        // duplicaría el trabajo más pesado del pipeline en una instancia de 2 GB.
        stage('Build de imágenes') {
            when { not { anyOf { branch 'test'; branch 'prod' } } }
            steps {
                sh 'docker build -t spotit-backend:$ETIQUETA backend'
                sh 'docker build -t spotit-frontend:$ETIQUETA frontend'
            }
            post {
                always {
                    sh 'docker image rm spotit-backend:$ETIQUETA spotit-frontend:$ETIQUETA 2>/dev/null || true'
                }
            }
        }

        stage('Despliegue: test') {
            when { branch 'test' }
            steps {
                script { desplegar('test', 'spotit-env-test') }
            }
        }

        stage('Despliegue: prod') {
            when { branch 'prod' }
            steps {
                script { desplegar('prod', 'spotit-env-prod') }
            }
        }
    }

    post {
        always {
            sh 'rm -f .env'
        }
        success {
            echo "OK: ${env.BRANCH_NAME} ${env.ETIQUETA}"
        }
        failure {
            echo "Falló ${env.BRANCH_NAME} ${env.ETIQUETA}: revisa la etapa en rojo."
        }
    }
}
