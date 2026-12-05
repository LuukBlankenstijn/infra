{ config, pkgs, ... }:
let
  tls = config.cfg.deviceCert;
  check = pkgs.writeShellApplication {
    name = "home-heartbeat-check";
    runtimeInputs = [
      pkgs.curl
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      topic="$(cat "$CREDENTIALS_DIRECTORY/topic")"
      down="$STATE_DIRECTORY/down"
      misses="$STATE_DIRECTORY/misses"

      active_alerts() {
        curl --silent --fail --max-time 30 \
          --cert ${tls.certFile} --key ${tls.keyFile} \
          --get --data-urlencode "filter=alertname=~\"$1\"" \
          --data 'active=true&silenced=false&inhibited=false' \
          "https://metrics.luukblankenstijn.nl/alertmanager/api/v2/alerts"
      }

      answers() {
        curl --silent --fail --max-time 30 --output /dev/null "$1"
      }

      notify() {
        curl --silent --fail --max-time 30 \
          --header "Title: $1" \
          --header "Priority: $2" \
          --header "Tags: $3" \
          --data "$4" \
          "https://ntfy.sh/$topic" >/dev/null
      }

      failed=""
      if active_alerts 'Watchdog' | jq --exit-status 'length > 0' >/dev/null; then
        active_alerts 'MatrixAlert.+|AlertmanagerNotificationsFailing' | jq --exit-status 'length == 0' >/dev/null \
          || failed="$failed the Alertmanager reports that it cannot deliver alerts;"
      else
        failed="$failed no Watchdog alert is firing in the Alertmanager;"
      fi
      answers https://matrix.luukblankenstijn.nl/_matrix/client/versions || failed="$failed Synapse does not answer;"
      answers https://account.luukblankenstijn.nl/.well-known/openid-configuration || failed="$failed the Matrix login service does not answer;"

      if [ -z "$failed" ]; then
        rm --force "$misses"
        if [ -e "$down" ]; then
          notify "Home alerting is back" 3 white_check_mark \
            "Every check from the edge passes again (down since $(cat "$down"))."
          rm "$down"
        fi
        exit 0
      fi

      count=$(( $(cat "$misses" 2>/dev/null || echo 0) + 1 ))
      echo "$count" > "$misses"

      if [ "$count" -ge 2 ] && [ ! -e "$down" ]; then
        notify "Home alerting is down" 5 rotating_light \
          "Seen from the edge for 10 minutes:$failed alerts from home are not reaching the Alerts room."
        date --iso-8601=minutes > "$down"
      fi
    '';
  };
in
{
  sops.secrets."outside-alert-topic" = { };

  systemd.services.home-heartbeat-check = {
    description = "Alert on public ntfy.sh when home alerting stops working";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${check}/bin/home-heartbeat-check";
      DynamicUser = true;
      SupplementaryGroups = [ tls.group ];
      StateDirectory = "home-heartbeat";
      LoadCredential = [
        "topic:${config.sops.secrets."outside-alert-topic".path}"
      ];
    };
  };

  systemd.timers.home-heartbeat-check = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "10m";
      OnUnitActiveSec = "5m";
    };
  };
}
