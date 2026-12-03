// Pipeline de SpotIt. Ver docs/despliegue.md §7.
//
// Dos pipelines en Jenkins sobre este mismo archivo, como en la unidad 3 de la materia: jobs de
// tipo «Pipeline» con «Pipeline script from SCM» (Git), cada uno con su rama en «Branches to
// build» y el trigger «GitHub hook trigger for GITScm polling»:
//   - spotit-test  → rama test → pruebas y despliegue del entorno de pruebas (proyecto spotit-test)
//   - spotit-prod  → rama prod → pruebas y despliegue de producción          (proyecto spotit-prod)
// Un solo webhook en el repo (http://IP:8080/github-webhook/, evento push) dispara el job cuya
// rama recibió el push. Flujo de ramas: main (subida inicial) → develop →PR→ test →PR→ prod.
//
// Credenciales de Jenkins (nada de esto vive en el repo ni en el servidor):
// - github-spotit    Username with password: usuario de GitHub + token de solo lectura (lo usa
//                    la configuración Git de los dos jobs, no este archivo).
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
        // El checkout lo hace la primera etapa (se necesita saber qué rama trajo).
        skipDefaultCheckout()
        timestamps()
        disableConcurrentBuilds()
        timeout(time: 45, unit: 'MINUTES')
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    stages {
        stage('Checkout') {
            steps {
                script {
                    def datosGit = checkout scm
                    // En un job «Pipeline» la rama llega como origin/test u origin/prod.
                    def rama = (datosGit.GIT_BRANCH ?: env.BRANCH_NAME ?: '').replaceFirst(/^origin\//, '')
                    if (!(rama in ['test', 'prod'])) {
                        error("Este pipeline solo despliega las ramas test y prod; llegó «${rama}». Revisa «Branches to build» del job.")
                    }
                    env.ENTORNO = rama
                    env.ETIQUETA = sh(script: 'git rev-parse --short HEAD', returnStdout: true).trim()
                    // Proyecto de Compose propio de este build: redes, volúmenes y contenedores aparte.
                    env.COMPOSE_CI = "docker compose -p spotit-ci-${rama}-${env.BUILD_NUMBER} -f docker-compose.yml"
                }
                echo "Entorno ${env.ENTORNO}: commit ${env.ETIQUETA}"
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

        // Construye las imágenes de la versión y levanta el entorno (spotit-test o spotit-prod)
        // con el .env de su credencial. Solo llega aquí si todas las pruebas pasaron.
        stage('Despliegue') {
            steps {
                script { desplegar(env.ENTORNO, "spotit-env-${env.ENTORNO}") }
            }
        }
    }

    post {
        always {
            sh 'rm -f .env'
        }
        success {
            echo "OK: ${env.ENTORNO} desplegado con ${env.ETIQUETA}"
        }
        failure {
            echo "Falló ${env.ENTORNO ?: 'el pipeline'} ${env.ETIQUETA ?: ''}: revisa la etapa en rojo."
        }
    }
}
