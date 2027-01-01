#!/usr/bin/env bash
# Installe le serveur d'Aldérune sur un VPS Ubuntu ou Debian. À lancer en administrateur (root) :
#   curl -fsSL https://sntrvn.github.io/ald-rune/serveur-installer.sh | bash
# Relancer la commande ne casse rien : le monde, les réglages et les codes déjà en place sont gardés.
# Sans version publiée : bash serveur-installer.sh /chemin/vers/serveur.mjs
set -euo pipefail
BASE=/opt/alderune; DONNEES=/var/lib/alderune; PORT="${ALD_PORT:-27420}"; SOURCE="${ALD_SOURCE:-https://sntrvn.github.io/ald-rune}"; LOCAL="${1:-}"
dit() { printf '\n\033[1;35m%s\033[0m\n' "$*"; }; rate() { printf '\n\033[1;31m%s\033[0m\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || rate "Lance cette commande en administrateur (root)."
command -v apt-get >/dev/null || rate "Il faut un VPS sous Ubuntu ou Debian."
case "$(uname -m)" in x86_64) ARCH=x64;; aarch64) ARCH=arm64;; *) rate "Processeur non pris en charge : $(uname -m)";; esac
main() {
  dit "1/5  Outils"; export DEBIAN_FRONTEND=noninteractive; if ! { command -v curl && command -v openssl && command -v xz; } >/dev/null; then apt-get update -qq; apt-get install -y -qq curl ca-certificates openssl xz-utils >/dev/null; fi
  id alderune >/dev/null 2>&1 || useradd --system --home-dir "$DONNEES" --shell /usr/sbin/nologin alderune
  mkdir -p "$BASE/versions" "$DONNEES"
  if [ ! -x "$BASE/node/bin/node" ]; then dit "2/5  Moteur Node.js"; T=$(mktemp -d); N=https://nodejs.org/dist/latest-v22.x; F=$(curl -fsSL "$N/SHASUMS256.txt" | tee "$T/s" | awk '{print $2}' | grep "linux-$ARCH.tar.xz$"); curl -fsSL "$N/$F" -o "$T/$F"; (cd "$T" && grep " $F\$" s | sha256sum -c --quiet -) || rate "Node.js : téléchargement abîmé, relance la commande."; rm -rf "$BASE/node"; mkdir -p "$BASE/node"; tar -xJf "$T/$F" -C "$BASE/node" --strip-components=1 --no-same-owner; rm -rf "$T"; else dit "2/5  Moteur Node.js déjà là"; fi
  dit "3/5  Serveur d'Aldérune"
  if [ -n "$LOCAL" ]; then [ -f "$LOCAL" ] || rate "Fichier introuvable : $LOCAL"; V=$(cat "$(dirname "$LOCAL")/version" 2>/dev/null || true); [[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || rate "Il manque le fichier « version » à côté de serveur.mjs."; mkdir -p "$BASE/versions/$V"; cp "$LOCAL" "$BASE/versions/$V/serveur.mjs"; echo "$V" > "$BASE/versions/$V/version"; ln -sfn "$V" "$BASE/versions/actuelle"
  else SOURCE="$SOURCE" BASE="$BASE" "$BASE/node/bin/node" --input-type=module <<'JS'
import fs from 'fs'; import crypto from 'crypto'; import zlib from 'zlib';
const PUB = `-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEA+JaUhavKNtVN0tNuDTb4zf4nwkooC7SFr+FV9RcmwrM=
-----END PUBLIC KEY-----`, { SOURCE, BASE } = process.env, prend = async f => { const r = await fetch(SOURCE + '/' + f, { cache: 'no-store' }); if (!r.ok) throw new Error(f + ' : réponse ' + r.status); return Buffer.from(await r.arrayBuffer()); };
try {
  const j = JSON.parse(await prend('version.json?t=' + Date.now())); if (!crypto.verify(null, Buffer.from(j.data), PUB, Buffer.from(j.sig, 'base64'))) throw new Error('signature refusée'); const m = JSON.parse(j.data), s = m.serveur; if (!/^\d+\.\d+\.\d+$/.test(m.v)) throw new Error('version illisible'); if (!s || !/^[\w.-]+$/.test(s.file)) throw new Error(`la version ${m.v} est sortie sans fichier serveur`);
  const b = await prend(s.file); if (b.length !== s.size || crypto.createHash('sha256').update(b).digest('hex') !== s.sha256) throw new Error('fichier abîmé pendant le téléchargement'); const D = `${BASE}/versions/${m.v}`; fs.mkdirSync(D, { recursive: true }); fs.writeFileSync(D + '/serveur.mjs', zlib.brotliDecompressSync(b)); fs.writeFileSync(D + '/version', m.v); fs.rmSync(`${BASE}/versions/actuelle`, { force: true }); fs.symlinkSync(m.v, `${BASE}/versions/actuelle`); console.log('version ' + m.v + ', signature vérifiée');
} catch (e) { console.error('Impossible d’installer le serveur : ' + e.message); process.exit(1); }
JS
  fi
  dit "4/5  Certificat et service"
  [ -f "$DONNEES/certificat.pem" ] || openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -sha256 -days 7300 -nodes -keyout "$DONNEES/cle.pem" -out "$DONNEES/certificat.pem" -subj "/CN=alderune" 2>/dev/null
  chown -R alderune:alderune "$DONNEES" "$BASE/versions"; chmod 700 "$DONNEES"; chmod 600 "$DONNEES"/*.pem
  cat > /etc/systemd/system/alderune.service <<U
[Unit]
Description=Serveur Aldérune
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
User=alderune
Environment=NODE_ENV=production
ExecStart=$BASE/node/bin/node --max-old-space-size=2200 $BASE/versions/actuelle/serveur.mjs --donnees $DONNEES --versions $BASE/versions --port $PORT
Restart=always
RestartSec=3
SuccessExitStatus=75
TimeoutStopSec=20
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=$DONNEES $BASE/versions
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
[Install]
WantedBy=multi-user.target
U
  cat > /usr/local/bin/alderune <<C
#!/usr/bin/env bash
# alderune etat | joueurs | places 12 | reglages | aide …   ;   alderune journal | infos | importer <fichier> | arreter | demarrer
lance() { runuser -u alderune -- $BASE/node/bin/node $BASE/versions/actuelle/serveur.mjs --donnees $DONNEES "\$@"; }
[ "\$(id -u)" = 0 ] || { echo "Lance cette commande en administrateur (root)."; exit 1; }
case "\${1:-etat}" in
  journal) exec journalctl -u alderune -n "\${2:-80}" -f -o cat;;
  demarrer) exec systemctl start alderune;; arreter) exec systemctl stop alderune;;
  importer) [ -f "\${2:-}" ] || { echo "Quel fichier ? alderune importer options.json"; exit 1; }; T=\$(mktemp $DONNEES/import.XXXX); cat "\$2" > "\$T"; chown alderune "\$T"; systemctl stop alderune; lance --importer "\$T"; rm -f "\$T"; systemctl start alderune;;
  infos) IP=\$(curl -4fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print \$1}'); echo "Adresse     : \$IP:$PORT"; echo "Empreinte   : sha256/\$(openssl x509 -in $DONNEES/certificat.pem -outform der | openssl dgst -sha256 -binary | base64)"; echo "Code admin  : \$(cat $DONNEES/code-admin.txt 2>/dev/null || echo 'pas encore créé')";;
  *) lance --ordre "\$*";;
esac
C
  chmod 755 /usr/local/bin/alderune
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then ufw allow "$PORT/tcp" >/dev/null; echo "pare-feu : port $PORT ouvert"; fi
  systemctl daemon-reload; systemctl enable -q alderune; systemctl restart alderune
  dit "5/5  Démarrage"; for _ in $(seq 40); do sleep 1; alderune etat >/dev/null 2>&1 && break; done; alderune etat || rate "Le serveur ne démarre pas. Regarde : alderune journal"
  dit "C'est prêt. Envoie l'adresse et l'empreinte à Claude. Le code admin est pour toi seul : garde-le, ne l'envoie à personne."; alderune infos
}
main
