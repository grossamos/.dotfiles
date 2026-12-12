{ pkgs, ... }:

let
  dockerfile = pkgs.writeText "cisco-vpn.Dockerfile" ''
    FROM fedora:41
    RUN dnf install -y iproute iptables-nft procps-ng python3 gtk3 webkit2gtk4.1 dbus-x11 libXtst mesa-dri-drivers adwaita-icon-theme google-noto-sans-fonts && dnf clean all
    COPY syslog-sink /usr/local/bin/syslog-sink
    COPY entrypoint /usr/local/bin/entrypoint
    COPY xdg-open /usr/bin/xdg-open
    COPY xdg-open /usr/local/bin/xdg-open
    COPY cisco.rpm /tmp/cisco.rpm
    RUN dnf install -y /tmp/cisco.rpm && dnf clean all && rm /tmp/cisco.rpm
    CMD ["/usr/local/bin/entrypoint"]
  '';

  # Docker bind-mounts /etc/resolv.conf and /etc/hosts, and the Cisco agent renames
  # them to back them up ("Device or resource busy" aborts the tunnel). Turn them
  # into plain files first, then forward logs to stdout and run the agent.
  entrypoint = pkgs.writeScript "entrypoint" ''
    #!/bin/sh
    for f in resolv.conf hosts; do
      cp /etc/$f /tmp/$f.keep && umount /etc/$f && cp /tmp/$f.keep /etc/$f
    done
    syslog-sink &
    exec /opt/cisco/secureclient/bin/vpnagentd -execv_instance
  '';

  # Stand-in for xdg-open inside the container: hands URLs to the host, which opens them.
  fakeXdgOpen = pkgs.writeScript "xdg-open" ''
    #!/bin/sh
    echo "$1" >> /run/browser/urls
  '';

  # Minimal syslog/journal listener. docker logs only shows whole lines, and
  # syslog datagrams have no newline; the agent may also log via the journal socket.
  syslogSink = pkgs.writeScript "syslog-sink" ''
    #!/usr/bin/python3 -u
    import os, selectors, socket
    sel = selectors.DefaultSelector()
    for path in ("/dev/log", "/run/systemd/journal/socket", "/run/systemd/journal/dev-log"):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        s.bind(path)
        os.chmod(path, 0o666)
        sel.register(s, selectors.EVENT_READ)
    while True:
        for key, _ in sel.select():
            msg = key.fileobj.recv(65536).decode(errors="replace").rstrip("\0\n")
            print(msg.replace("\n", " | "), flush=True)
  '';

  vpn = pkgs.writeShellApplication {
    name = "vpn";

    # Spurious "arithmetic" warning on plain name=value assignments.
    excludeShellChecks = [ "SC2100" ];

    runtimeInputs = [
      pkgs.docker
      pkgs.coreutils
      pkgs.xdg-utils
      pkgs.xhost
      pkgs.iproute2
      pkgs.gawk
    ];

    text = ''
      # sudo and resolvectl live outside the pinned PATH on NixOS.
      export PATH="$PATH:/run/wrappers/bin:/run/current-system/sw/bin"

      name=cisco-vpn
      image=cisco-secure-client
      cisco=/opt/cisco/secureclient/bin/vpn

      if [ "''${1:-}" = "--rebuild" ]; then
        docker image rm -f "$image" >/dev/null 2>&1 || true
        shift
      fi

      host="''${1:-''${VPN_HOST:-vpn.uni.lu/MFA}}"

      browserdir="''${XDG_RUNTIME_DIR:-/tmp}/cisco-vpn-browser"
      mkdir -p "$browserdir"
      : > "$browserdir/urls"

      cleanup() {
        trap - EXIT INT TERM
        echo
        echo "Tearing down VPN..."
        docker exec "$name" "$cisco" disconnect >/dev/null 2>&1 || true
        # Removing the container kills vpnagentd, which removes the tun device,
        # its routes and any firewall state it added.
        docker rm -f "$name" >/dev/null 2>&1 || true
        [ -z "''${opener:-}" ] || kill "$opener" 2>/dev/null || true
        rm -rf "$browserdir"
        xhost -SI:localuser:root >/dev/null 2>&1 || true
        # The DNS settings were attached to the tunnel link, which dies with the container.
        echo "Networking restored."
      }

      if docker inspect "$name" >/dev/null 2>&1; then
        echo "Removing stale $name container from a previous run"
        docker rm -f "$name" >/dev/null
      fi

      # Rebuild when the image is missing or was built from an older Dockerfile.
      built=$(docker image inspect "$image" --format '{{index .Config.Labels "dockerfile"}}' 2>/dev/null || true)
      if [ "$built" != "${dockerfile}" ]; then
        rpms=("$HOME"/.vpn/cisco-secure-client-vpn-*.rpm)
        rpm="''${rpms[-1]}"
        echo "Building $image from $rpm"
        ctx=$(mktemp -d)
        cp "$rpm" "$ctx/cisco.rpm"
        cp ${fakeXdgOpen} "$ctx/xdg-open"
        cp ${syslogSink} "$ctx/syslog-sink"
        cp ${entrypoint} "$ctx/entrypoint"
        docker build -t "$image" --label "dockerfile=${dockerfile}" -f ${dockerfile} "$ctx"
        rm -rf "$ctx"
      fi

      trap cleanup EXIT INT TERM

      # The CLI can't do SAML/MFA logins, so the GUI runs in the container and
      # shows up on the host's X server (XWayland).
      # Let the container's root user talk to the X server (revoked on exit).
      xhost +SI:localuser:root
      gui=(-e "DISPLAY=''${DISPLAY:-:0}" -v /tmp/.X11-unix:/tmp/.X11-unix)
      if [ -n "''${XAUTHORITY:-}" ]; then
        gui+=(-e XAUTHORITY=/tmp/.Xauthority -v "$XAUTHORITY:/tmp/.Xauthority:ro")
      fi

      # Host networking so the tunnel, routes and DNS land on the host itself.
      docker run -d --name "$name" \
        --network host \
        --privileged \
        --device /dev/net/tun \
        -v "$browserdir:/run/browser" \
        -e WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 \
        -e WEBKIT_DISABLE_COMPOSITING_MODE=1 \
        -e WEBKIT_DISABLE_DMABUF_RENDERER=1 \
        -e LIBGL_ALWAYS_SOFTWARE=1 \
        "''${gui[@]}" \
        "$image" >/dev/null

      # Open login URLs the container asks for in the host's browser. The SAML
      # callback goes to localhost, which is shared via host networking.
      tail -n0 -F "$browserdir/urls" | while read -r url; do
        xdg-open "$url" >/dev/null 2>&1 &
      done &
      opener=$!

      echo -n "Waiting for vpnagentd"
      for _ in $(seq 1 30); do
        if docker exec "$name" "$cisco" state >/dev/null 2>&1; then
          break
        fi
        echo -n "."
        sleep 1
      done
      echo

      docker exec -d "$name" /opt/cisco/secureclient/bin/vpnui
      echo "Cisco Secure Client window opened: connect to $host and finish the MFA login."

      echo -n "Waiting for the tunnel"
      until docker exec "$name" "$cisco" state 2>/dev/null | grep -q "state: Connected"; do
        if ! docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null | grep -q true; then
          echo "VPN container exited." >&2
          exit 1
        fi
        echo -n "."
        sleep 2
      done
      echo

      # The client rewrites resolv.conf inside the container; hand its DNS servers
      # and search domains to systemd-resolved, attached to the tunnel link so they
      # vanish with the tunnel. (The resolvconf shim insists on a real interface.)
      tun=$(ip -br link | awk '$1 ~ /^(cscotun|tun)/ { print $1; exit }')
      resolv=$(docker exec "$name" cat /etc/resolv.conf)
      servers=$(echo "$resolv" | awk '$1 == "nameserver" { print $2 }')
      domains=$(echo "$resolv" | awk '$1 == "search" || $1 == "domain" { for (i = 2; i <= NF; i++) print $i }' | sort -u)
      if [ -n "$tun" ] && [ -n "$servers" ]; then
        # shellcheck disable=SC2086
        { sudo resolvectl dns "$tun" $servers &&
          sudo resolvectl domain "$tun" $domains; } ||
          echo "warning: could not apply VPN DNS to the host" >&2
      else
        echo "warning: no tunnel interface or DNS servers found; VPN DNS not applied" >&2
      fi

      echo "VPN up. Press Ctrl-C to disconnect and restore normal networking."
      while docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null | grep -q true; do
        sleep 2
      done
      echo "VPN container exited."
    '';
  };
in
{
  home.packages = [ vpn ];
}
