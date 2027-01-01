# Headless GUI test image for the Acreetion Experience (Rust + GTK4).
#
# Docker gives us a throwaway root filesystem with a virtual X server
# (Xvfb) — the app runs exactly like it does on the live ISO / first boot,
# writes /etc/hosts, /etc/hostname, /root/.credentials.txt, calls chpasswd,
# and nothing touches the host.
#
# Build + run from the repo root:
#   docker build -f tests/gui/Dockerfile -t acreetion-experience-test .
#   docker run --rm -v "$PWD/tests/gui/out:/out" acreetion-experience-test
#
# Screenshots of every page land in /out (mounted from the host).
FROM archlinux:latest

RUN pacman -Syu --noconfirm \
 && pacman -S --noconfirm --needed \
        rust gtk4 pkgconf \
        xorg-server-xvfb xdotool imagemagick \
        ttf-dejavu shadow \
 && pacman -Scc --noconfirm

COPY installer/acreetion-experience /src
WORKDIR /src
RUN cargo build --release --locked \
 && install -Dm755 target/release/acreetion-experience /usr/local/bin/acreetion-experience

COPY tests/gui/run-tests.sh /run-tests.sh
RUN chmod +x /run-tests.sh
ENTRYPOINT ["/run-tests.sh"]
