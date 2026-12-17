// Copy to the root of your project's repository.
pipeline {
  agent none
  options { timeout(time: 1, unit: 'HOURS') }

  stages {
    stage('Build') {
      parallel {
        stage('Linux') {
          agent { label 'linux' }          // needs a node labelled "linux"
          steps {
            sh 'make'                      // EDIT: Linux build command
          }
        }
        stage('Windows') {
          agent { label 'windows' }
          steps {
            bat 'build.bat'                // EDIT: Windows build command
          }
          post {
            success {
              // EDIT: path to your build output
              archiveArtifacts artifacts: 'build/**/*.exe', allowEmptyArchive: true
            }
          }
        }
      }
    }
  }
}
