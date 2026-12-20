# Flutter's standard Linux SDK archive is x64, so this builder targets linux/amd64.
FROM ubuntu:24.04@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a

# Match the SDK used to generate the pilot's verified pubspec.lock and APK.
ARG FLUTTER_VERSION=3.22.3
ARG FLUTTER_SHA256=9c5f70ba118b9163552144901a2efd91d40b22a68a04e67271d6a5ad936e8368
ARG ANDROID_TOOLS=15859902
ARG ANDROID_TOOLS_SHA256=4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash ca-certificates curl file git unzip xz-utils zip \
    openjdk-17-jdk-headless libglu1-mesa libgtk-3-0t64 libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*

ENV ANDROID_HOME=/opt/android-sdk
ENV ANDROID_SDK_ROOT=/opt/android-sdk
ENV JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
ENV FLUTTER_ROOT=/opt/flutter
ENV PATH=/opt/flutter/bin:/opt/android-sdk/cmdline-tools/latest/bin:/opt/android-sdk/platform-tools:$PATH

RUN curl --fail --location --retry 3 \
      "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" -o /tmp/flutter.tar.xz \
    && echo "${FLUTTER_SHA256}  /tmp/flutter.tar.xz" | sha256sum -c - \
    && tar -xJf /tmp/flutter.tar.xz -C /opt \
    && rm /tmp/flutter.tar.xz

RUN mkdir -p "$ANDROID_HOME/cmdline-tools" \
    && curl --fail --location --retry 3 \
      "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_TOOLS}_latest.zip" -o /tmp/android-tools.zip \
    && echo "${ANDROID_TOOLS_SHA256}  /tmp/android-tools.zip" | sha256sum -c - \
    && unzip -q /tmp/android-tools.zip -d /tmp/android-tools \
    && mv /tmp/android-tools/cmdline-tools "$ANDROID_HOME/cmdline-tools/latest" \
    && rm -r /tmp/android-tools /tmp/android-tools.zip \
    && yes | sdkmanager --sdk_root="$ANDROID_HOME" --licenses >/dev/null \
    && sdkmanager --sdk_root="$ANDROID_HOME" \
      "platform-tools" "platforms;android-34" "platforms;android-35" \
      "build-tools;34.0.0" "ndk;23.1.7779620"

RUN git config --global --add safe.directory "$FLUTTER_ROOT" \
    && flutter config --no-analytics \
    && flutter precache --android \
    && flutter --version

WORKDIR /workspace
COPY scripts/verify-android.sh /usr/local/bin/verify-android
COPY scripts/release-android.sh /usr/local/bin/release-android
RUN sed -i 's/\r$//' /usr/local/bin/verify-android /usr/local/bin/release-android \
    && chmod +x /usr/local/bin/verify-android /usr/local/bin/release-android
CMD ["verify-android"]
