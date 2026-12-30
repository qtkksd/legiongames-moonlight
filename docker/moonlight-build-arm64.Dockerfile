FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV PATH=/usr/lib/qt6/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin
ENV APPIMAGE_EXTRACT_AND_RUN=1

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential cmake ninja-build pkg-config git wget ca-certificates gnupg \
    autoconf automake libtool nasm yasm python3-pip \
    qt6-base-dev qt6-declarative-dev libqt6svg6-dev \
    qml6-module-qtquick-controls qml6-module-qtquick-templates qml6-module-qtquick-layouts \
    qml6-module-qtqml-workerscript qml6-module-qtquick-window qml6-module-qtquick \
    libgbm-dev libdrm-dev libfreetype-dev libasound2-dev libdbus-1-dev \
    libegl1-mesa-dev libgl1-mesa-dev libgles2-mesa-dev libglu1-mesa-dev \
    libibus-1.0-dev libpulse-dev libudev-dev libx11-dev libxcursor-dev libxext-dev \
    libxi-dev libxinerama-dev libxkbcommon-dev libxrandr-dev libxss-dev libxt-dev \
    libxv-dev libxxf86vm-dev libxcb-dri3-dev libx11-xcb-dev libxfixes-dev libxtst-dev \
    wayland-protocols libopus-dev libvdpau-dev libgl-dev libpipewire-0.3-dev liburing-dev \
    libvulkan-dev vulkan-tools glslang-tools glslang-dev \
    libssl-dev libqt6opengl6-dev libsecret-1-dev \
    && rm -rf /var/lib/apt/lists/*

RUN pip3 install --no-cache-dir meson

RUN git clone --depth 1 --branch release-3.4.4 https://github.com/libsdl-org/SDL /tmp/SDL \
    && cmake -DSDL_KMSDRM=OFF -DSDL_TEST_LIBRARY=OFF -DSDL_INSTALL_DOCS=OFF -S /tmp/SDL -B /tmp/SDL/build \
    && cmake --build /tmp/SDL/build -j"$(nproc)" \
    && cmake --install /tmp/SDL/build \
    && rm -rf /tmp/SDL

RUN git clone --depth 1 --branch release-2.32.66 https://github.com/libsdl-org/sdl2-compat /tmp/sdl2-compat \
    && cmake -DSDL2COMPAT_TESTS=OFF -S /tmp/sdl2-compat -B /tmp/sdl2-compat/build \
    && cmake --build /tmp/sdl2-compat/build -j"$(nproc)" \
    && cmake --install /tmp/sdl2-compat/build \
    && rm -rf /tmp/sdl2-compat

RUN git clone --depth 1 --branch release-2.22.0 --recurse-submodules --shallow-submodules https://github.com/libsdl-org/SDL_ttf /tmp/SDL_ttf \
    && cd /tmp/SDL_ttf \
    && ./autogen.sh \
    && ./configure \
    && make -j"$(nproc)" \
    && make install \
    && cd / \
    && rm -rf /tmp/SDL_ttf

RUN git clone --depth 1 --branch 2.23.0 https://github.com/intel/libva /tmp/libva \
    && cd /tmp/libva \
    && ./autogen.sh \
    && ./configure --enable-x11 \
    && make -j"$(nproc)" \
    && make install \
    && cd / \
    && rm -rf /tmp/libva

RUN git clone --depth 1 --branch v7.360.1 --recurse-submodules --shallow-submodules https://github.com/haasn/libplacebo /tmp/libplacebo \
    && cd /tmp/libplacebo \
    && meson setup build -Dvulkan=enabled -Dopengl=disabled -Ddemos=false \
    && ninja -C build \
    && ninja install -C build \
    && cd / \
    && rm -rf /tmp/libplacebo

RUN git clone --depth 1 --branch 1.5.3 https://code.videolan.org/videolan/dav1d.git /tmp/dav1d \
    && cd /tmp/dav1d \
    && meson setup build -Ddefault_library=static -Dbuildtype=release -Denable_tools=false -Denable_tests=false \
    && ninja -C build \
    && ninja install -C build \
    && cd / \
    && rm -rf /tmp/dav1d

RUN git clone --depth 1 --branch v1.4.313 https://github.com/KhronosGroup/Vulkan-Headers /tmp/Vulkan-Headers \
    && cmake -S /tmp/Vulkan-Headers -B /tmp/Vulkan-Headers/build -DCMAKE_INSTALL_PREFIX=/usr/local \
    && cmake --build /tmp/Vulkan-Headers/build --target install \
    && rm -rf /tmp/Vulkan-Headers \
    && ldconfig

RUN git clone --depth 1 --branch n8.1 https://github.com/FFmpeg/FFmpeg /tmp/FFmpeg \
    && cd /tmp/FFmpeg \
    && ./configure --enable-pic --disable-static --enable-shared --disable-all --disable-autodetect \
        --enable-avcodec --enable-avformat --enable-swscale \
        --enable-decoder=h264 --enable-decoder=hevc --enable-decoder=av1 \
        --enable-vaapi --enable-hwaccel=h264_vaapi --enable-hwaccel=hevc_vaapi --enable-hwaccel=av1_vaapi \
        --enable-vdpau --enable-hwaccel=h264_vdpau --enable-hwaccel=hevc_vdpau --enable-hwaccel=av1_vdpau \
        --enable-libdrm --enable-vulkan --enable-hwaccel=h264_vulkan --enable-hwaccel=hevc_vulkan --enable-hwaccel=av1_vulkan \
        --enable-libdav1d --enable-decoder=libdav1d \
    && make -j"$(nproc)" \
    && make install \
    && cd / \
    && rm -rf /tmp/FFmpeg

RUN wget -qO /usr/local/bin/linuxdeployqt https://github.com/probonopd/linuxdeployqt/releases/download/continuous/linuxdeployqt-continuous-aarch64.AppImage \
    && chmod +x /usr/local/bin/linuxdeployqt \
    && ldconfig

RUN apt-get update && apt-get install -y --no-install-recommends libssl-dev && rm -rf /var/lib/apt/lists/*

RUN cp /usr/local/lib/pkgconfig/sdl2-compat.pc /usr/local/lib/pkgconfig/sdl2.pc

RUN apt-get update && apt-get install -y --no-install-recommends libqt6opengl6-dev && rm -rf /var/lib/apt/lists/*

CMD ["/bin/bash"]
