export F=/opt/flutter/flutter
export FLUTTER_ROOT=$F
export D=$F/bin/cache/dart-sdk/bin/dart
export G=/opt/gradle/gradle-9.8.1/bin/gradle
export PATH=$JAVA_HOME/bin:$F/bin:$PATH
export E=$F/bin/cache/artifacts/engine
export ANDROID_SDK_ROOT=$ANDROID_HOME
export PUB_CACHE=/root/.pub-cache
export GRADLE_OPTS=-Dorg.gradle.native=false
mkdir -p buildcache/{jni/arm64-v8a,assets} out

