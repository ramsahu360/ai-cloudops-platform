pipeline {
  agent any

  environment {
    DOCKERHUB_USER = 'ramsahu360'
    K8S_NAMESPACE  = 'cloudops'
    IMAGE_TAG      = "${env.BUILD_NUMBER}"
    KUBECONFIG     = '/var/lib/jenkins/.kube/config'
  }

  stages {
    stage('Checkout') {
      steps { checkout scm }
    }

    stage('Docker Build & Push') {
      steps {
        withCredentials([usernamePassword(
          credentialsId: 'dockerhub-creds',
          usernameVariable: 'DH_USER',
          passwordVariable: 'DH_PASS'
        )]) {
          sh '''
            set -e
            echo "$DH_PASS" | docker login -u "$DH_USER" --password-stdin
            for svc in api-gateway auth-service resource-collector cost-analysis ai-intelligence monitoring-alerts reporting-service; do
              docker build -f backend/$svc/Dockerfile -t $DOCKERHUB_USER/cloudops-$svc:$IMAGE_TAG -t $DOCKERHUB_USER/cloudops-$svc:latest .
              docker push $DOCKERHUB_USER/cloudops-$svc:$IMAGE_TAG
              docker push $DOCKERHUB_USER/cloudops-$svc:latest
            done
            docker build -f frontend/Dockerfile --build-arg VITE_API_BASE_URL=/api/v1 -t $DOCKERHUB_USER/cloudops-frontend:$IMAGE_TAG -t $DOCKERHUB_USER/cloudops-frontend:latest .
            docker push $DOCKERHUB_USER/cloudops-frontend:$IMAGE_TAG
            docker push $DOCKERHUB_USER/cloudops-frontend:latest
          '''
        }
      }
    }

    stage('Deploy to K3s') {
      steps {
        sh '''
          set -e
          for svc in api-gateway auth-service resource-collector cost-analysis ai-intelligence monitoring-alerts reporting-service frontend; do
            kubectl set image deployment/$svc $svc=$DOCKERHUB_USER/cloudops-$svc:$IMAGE_TAG -n $K8S_NAMESPACE
          done
          kubectl rollout status deployment/api-gateway deployment/frontend -n $K8S_NAMESPACE --timeout=120s
        '''
      }
    }

    stage('Verify') {
      steps {
        sh 'kubectl get pods,svc -n $K8S_NAMESPACE && curl -sf http://13.115.54.240:30080/health'
      }
    }
  }

  post {
    always { sh 'docker logout || true' }
  }
}
