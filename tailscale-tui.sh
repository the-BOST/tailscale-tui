#!/usr/bin/env bash
# tailscale-tui.sh — TUI temps réel pour Tailscale (bash pur)
# Dépendances : tailscale, jq.  Navigation à une touche, rafraîchissement auto toutes les 2 s.

TS=tailscale
# switch --list (et d'autres) exigent root : on se relance via sudo
(( EUID )) && exec sudo -- "$0" "$@"
# garder l'utilisateur réel pour SSH par défaut et les chemins ($HOME/...)
[[ -n $SUDO_USER ]] && { USER=$SUDO_USER; HOME=$(getent passwd "$USER" | cut -d: -f6); }
for d in jq "$TS"; do command -v "$d" >/dev/null || { echo "[!] '$d' manquant"; exit 1; }; done

# --- Couleurs truecolor ---
E=$'\e'
G="$E[38;2;0;255;0m"; GD="$E[38;2;0;150;0m"; GL="$E[38;2;0;70;0m"
BGK="$E[48;2;0;0;0m"; SEL="$E[48;2;0;255;0m$E[38;2;0;0;0m"; BO="$E[1m"
R="$E[0m$BGK$G"

LOGO=(
'████████╗ █████╗ ██╗██╗     ███████╗ ██████╗ █████╗ ██╗     ███████╗'
'╚══██╔══╝██╔══██╗██║██║     ██╔════╝██╔════╝██╔══██╗██║     ██╔════╝'
'   ██║   ███████║██║██║     ███████╗██║     ███████║██║     █████╗  '
'   ██║   ██╔══██║██║██║     ╚════██║██║     ██╔══██║██║     ██╔══╝  '
'   ██║   ██║  ██║██║███████╗███████║╚██████╗██║  ██║███████╗███████╗'
'   ╚═╝   ╚═╝  ╚═╝╚═╝╚══════╝╚══════╝ ╚═════╝╚═╝  ╚═╝╚══════╝╚══════╝'
)
TABS=("Dashboard" "Machines" "Réseaux" "Switches" "Exit node" "Outils")
SW_KEYS=(accept-routes accept-dns shields-up ssh webclient exit-node-allow-lan-access advertise-exit-node auto-update)
SW_DESC=("Accepter les subnet routes des autres" "DNS Tailscale (MagicDNS)" "Bloquer toutes les connexions entrantes"
         "Serveur Tailscale SSH" "Web client admin (port 5252)" "Garder l'accès LAN avec un exit node"
         "Proposer CETTE machine comme exit node" "Mises à jour automatiques")
TOOLS=("Connecter (up)" "Déconnecter (down)" "Login (QR code)" "Logout du compte courant"
       "Changer le hostname" "Annoncer des subnet routes" "Netcheck (NAT, UDP, DERP)" "Ping une cible"
       "État DNS" "Statut serve / funnel" "Récupérer les fichiers Taildrop" "Tailnet lock status"
       "Métriques" "Mes IP" "tailscale status (brut)" "Version" "Mettre à jour Tailscale" "Bugreport")

TAB=0; SELS=(0 0 0 0 0 0); HIST=(); TOAST=""; TOAST_T=0; LR=-10
declare -A PRX PTX RRX RTX

# --- Terminal ---
term_on()  { stty -echo 2>/dev/null; printf '%s' "$E[?1049h$E[?25l$R$E[2J"; }
term_off() { printf '%s' "$E[0m$E[?25h$E[?1049l"; stty echo 2>/dev/null; }
trap term_off EXIT; trap 'exit 0' INT TERM

# --- Utilitaires ---
pad() { local s="${2:0:$1}"; printf -v PAD '%s%*s' "$s" $(( $1 - ${#s} )) ''; }
hr()  { local b=${1:-0} u=(B K M G T) i=0; (( b < 0 )) && b=0
        while (( b >= 10240 && i < 4 )); do b=$((b/1024)); ((i++)); done; HR="$b${u[i]}"; }
toast() { TOAST="$1"; TOAST_T=$SECONDS; }

key() { # lit une touche (timeout $1) -> K
    K=""; local c r
    IFS= read -rsn1 -t "$1" c || return 1
    if [[ $c == "$E" ]]; then
        IFS= read -rsn2 -t 0.02 r
        case $r in
            '[A') K=up;; '[B') K=down;; '[C') K=right;; '[D') K=left;;
            '[5') read -rsn1 -t 0.02; K=pgup;; '[6') read -rsn1 -t 0.02; K=pgdn;;
            '[H'|'OH') K=home;; '[F'|'OF') K=end;; *) K=esc;;
        esac
    elif [[ $c == "" ]]; then K=enter
    elif [[ $c == $'\t' ]]; then K=tab
    elif [[ $c == ' ' ]]; then K=space
    else K=$c; fi
}

prompt() { # $1 libellé, $2 défaut -> REPLY ; Échap/vide = annulé
    printf '%s' "$E[$LINES;1H$SEL$E[K $1 $R $E[?25h"
    IFS= read -e -r -i "${2:-}" REPLY; printf '%s' "$E[?25l"
    [[ -n $REPLY ]]
}
confirm() { printf '%s' "$E[$LINES;1H$SEL$E[K $1 (o/N) $R"; key 30; [[ $K == [oOyY] ]]; }

fg_cmd() { # commande interactive hors de la TUI
    term_off; clear; printf '%s>>> %s%s\n\n' "$G" "$*" "$E[0m"
    "$@"; printf '\n%s[touche pour revenir]%s' "$G" "$E[0m"; read -rsn1; term_on
}

do_set() {
    local out
    if out=$("$TS" set "$@" 2>&1); then toast "✔ tailscale set $*"; else toast "✘ ${out%%$'\n'*}"; fi
    LR=-10
}

# --- Pager temps réel : affiche la sortie d'une commande pendant qu'elle tourne ---
pager() { # $1 titre, $2 fichier, $3 pid (0 = texte statique)
    local title="$1" f="$2" pid="$3" off=0 follow=1 n h i s run
    while :; do
        mapfile -t VL <"$f"; n=${#VL[@]}; h=$((LINES-3))
        run=0; (( pid )) && kill -0 "$pid" 2>/dev/null && run=1
        (( follow )) && off=$(( n > h ? n - h : 0 ))
        pad "$COLS" " ◆ $title $( ((run)) && echo '⟳ en cours…' || echo '✔ terminé')"
        s="$E[H$R$SEL$PAD$R"
        for ((i=0; i<h; i++)); do pad "$COLS" "${VL[off+i]}"; s+="$E[$((i+2));1H$G$PAD"; done
        pad "$COLS" " ↑↓ PgUp PgDn défiler · Fin suivre · q/Échap/← retour ($((off+1))-$((off+h<n?off+h:n))/$n)"
        s+="$E[$LINES;1H$GD$PAD$R"; printf '%s' "$s"
        key 0.3 || continue
        case $K in
            up|k)   follow=0; ((off>0)) && ((off--));;
            down|j) ((off<n-h)) && ((off++)); ((off>=n-h)) && follow=1;;
            pgup)   follow=0; off=$((off-h<0?0:off-h));;
            pgdn)   off=$((off+h)); ((off>=n-h)) && { off=$((n>h?n-h:0)); follow=1; };;
            home)   follow=0; off=0;;
            end)    follow=1;;
            q|esc|left) break;;
        esac
    done
    (( pid )) && kill "$pid" 2>/dev/null
    rm -f "$f"; LR=-10
}
view_cmd()  { local f; f=$(mktemp); local t="$1"; shift; "$@" >"$f" 2>&1 & pager "$t" "$f" $!; }
view_text() { local f; f=$(mktemp); printf '%s\n' "$2" >"$f"; pager "$1" "$f" 0; }

# --- Données ---
# @tsv + IFS=tab fusionne les champs vides (ex : OS "" juste après un switch) et décale tout -> on remplace "" par "-"
NOEMPTY='map(if . == null or . == "" then "-" else . end) | @tsv'
refresh() {
    local S P now dt
    LR=$SECONDS   # en tête : même si une étape échoue, pas de re-refresh à chaque tour
    S=$("$TS" status --json 2>/dev/null) || S='{}'
    P=$("$TS" debug prefs 2>/dev/null) || P='{}'
    STATUS_JSON=$S
    IFS=$'\t' read -r STATE HOST IP4 IP6 DNS TAILNET VER <<<"$(jq -r '[.BackendState//"?", .Self.HostName//"-",
        .Self.TailscaleIPs[0]//"-", .Self.TailscaleIPs[1]//"-", .Self.DNSName//"-", .CurrentTailnet.Name//"-", .Version//"-"] | '"$NOEMPTY" <<<"$S")"
    IFS=$'\t' read -r ACCOUNT ROUTES <<<"$(jq -r '[.Config.UserProfile.LoginName//"-",
        ((.AdvertiseRoutes//[]) | map(select(.!="0.0.0.0/0" and .!="::/0")) | join(","))] | '"$NOEMPTY" <<<"$P")"
    mapfile -t SWV < <(jq -r '(.RouteAll//false),(.CorpDNS//false),(.ShieldsUp//false),(.RunSSH//false),(.RunWebClient//false),
        (.ExitNodeAllowLANAccess//false),((.AdvertiseRoutes//[])|any(.=="0.0.0.0/0")),(.AutoUpdate.Apply//false)' <<<"$P")

    # Machines : ip host os online exit exitopt conn rx tx
    mapfile -t PEERS < <(jq -r '.Peer // {} | to_entries | map(.value)
        | sort_by((.Online|not), ((.HostName//"")|ascii_downcase)) | .[]
        | [(.TailscaleIPs[0]//"-"), .HostName, .OS, (if .Online then 1 else 0 end), (if .ExitNode then 1 else 0 end),
           (if .ExitNodeOption then 1 else 0 end),
           (if (.CurAddr//"")!="" then "direct" elif (.Relay//"")!="" then "relay:"+.Relay else "-" end),
           (.RxBytes//0), (.TxBytes//0)] | '"$NOEMPTY" <<<"$S")

    # Débits (delta entre deux rafraîchissements)
    now=$(date +%s%3N); dt=$(( now - ${LAST_MS:-now} )); LAST_MS=$now
    local p ip host os on ex exo conn rx tx tot=0
    RRX=(); RTX=()
    NON=0; EXIT_CUR=""; EXIT_NAME="aucun"
    for p in "${PEERS[@]}"; do
        IFS=$'\t' read -r ip host os on ex exo conn rx tx <<<"$p"
        if (( dt > 0 )) && [[ -n ${PRX[$ip]} ]]; then
            RRX[$ip]=$(( (rx - PRX[$ip]) * 1000 / dt )); RTX[$ip]=$(( (tx - PTX[$ip]) * 1000 / dt ))
        else RRX[$ip]=0; RTX[$ip]=0; fi
        PRX[$ip]=$rx; PTX[$ip]=$tx
        tot=$(( tot + RRX[$ip] + RTX[$ip] ))
        (( on )) && ((NON++))
        (( ex )) && { EXIT_CUR=$ip; EXIT_NAME=$host; }
    done
    TOT_RX=0; TOT_TX=0
    for ip in "${!RRX[@]}"; do TOT_RX=$((TOT_RX + RRX[$ip])); TOT_TX=$((TOT_TX + RTX[$ip])); done
    HIST+=("$tot"); (( ${#HIST[@]} > 300 )) && HIST=("${HIST[@]:1}")

    # Réseaux (profils) : ID  Tailnet  Account(*=actif)
    NET_ID=(); NET_TN=(); NET_ACC=(); NET_ACT=()
    local id tn acc
    while read -r id tn acc; do
        [[ -z $id || $id == ID ]] && continue
        NET_ID+=("$id"); NET_TN+=("$tn")
        if [[ $acc == *\* ]]; then NET_ACC+=("${acc%\*}"); NET_ACT+=(1); else NET_ACC+=("$acc"); NET_ACT+=(0); fi
    done < <("$TS" switch --list)
} 2>/dev/null   # aucune erreur (jq, tailscale) ne doit s'écrire par-dessus la TUI

# --- Rendu ---
add()  { FRAME+=("$1"); }
addp() { pad "$COLS" "$2"; FRAME+=("$1$PAD"); }   # ligne colorée, padée
kv()   { addp "$G" "$(printf '   %-12s %s' "$1" "$2")"; }

list() { # LIST[], LISTC[] (couleur), sel, hauteur
    local sel=$1 h=$2 n=${#LIST[@]} off=0 i
    (( sel >= h )) && off=$((sel - h + 1))
    for ((i=off; i<off+h && i<n; i++)); do
        pad "$COLS" " ${LIST[i]}"
        if (( i == sel )); then add "$SEL$PAD$R"; else add "${LISTC[i]:-$G}$PAD"; fi
    done
}

spark() { # sparkline sur $1 colonnes
    local w=$1 ch=(▁ ▂ ▃ ▄ ▅ ▆ ▇ █) n=${#HIST[@]} max=1 v i out=""
    local start=$(( n > w ? n - w : 0 ))
    for ((i=start; i<n; i++)); do (( HIST[i] > max )) && max=${HIST[i]}; done
    for ((i=start; i<n; i++)); do v=${HIST[i]}; out+="${ch[v * 7 / max]}"; done
    SPARK=$out
}

body_dashboard() {
    local on; [[ $STATE == Running ]] && on="● CONNECTÉ" || on="○ $STATE"
    add "$BO$G  ◆ CETTE MACHINE  $on$R"
    kv Hostname "$HOST"; kv IPv4 "$IP4"; kv IPv6 "$IP6"; kv DNS "$DNS"
    kv Tailnet "$TAILNET"; kv Compte "$ACCOUNT"; kv Version "$VER"
    kv "Exit node" "$EXIT_NAME"; kv Machines "$NON/${#PEERS[@]} en ligne"; kv Routes "$ROUTES"
    add ""
    hr "$TOT_RX"; local d=$HR; hr "$TOT_TX"
    add "$BO$G  ◆ TRAFIC TAILNET   ↓ $d/s   ↑ $HR/s$R"
    spark $((COLS - 4)); add "$G   $SPARK"
    add ""
    add "$BO$G  ◆ SWITCHES$R"
    local i line="" cell
    for i in "${!SW_KEYS[@]}"; do
        [[ ${SWV[i]} == true ]] && cell="■ ${SW_KEYS[i]}" || cell="□ ${SW_KEYS[i]}"
        pad 32 "$cell"; line+="$PAD"
        (( i % 2 == 1 )) && { addp "$G" "   $line"; line=""; }
    done
}

body_machines() {
    addp "$GD" "$(printf '   %-20s %-16s %-8s %-11s %9s %9s  %s' MACHINE IP OS CONNEXION '↓/s' '↑/s' INFO)"
    LIST=(); LISTC=()
    local p ip host os on ex exo conn rx tx info a b
    for p in "${PEERS[@]}"; do
        IFS=$'\t' read -r ip host os on ex exo conn rx tx <<<"$p"
        info=""; (( ex )) && info="◀ EXIT ACTIF"; (( !ex && exo )) && info="exit dispo"
        hr "${RRX[$ip]}"; a=$HR; hr "${RTX[$ip]}"; b=$HR
        LIST+=("$(printf '%s %-20.20s %-16s %-8.8s %-11.11s %9s %9s  %s' "$( ((on)) && echo ● || echo ○)" "$host" "$ip" "$os" "$conn" "$a" "$b" "$info")")
        (( on )) && LISTC+=("$G") || LISTC+=("$GD")
    done
    (( ${#LIST[@]} )) || { add "$GD   Aucune machine (Tailscale déconnecté ?)"; return; }
    list "${SELS[1]}" $((BH - 1))
}

body_reseaux() {
    addp "$GD" "$(printf '   %-6s %-34s %s' ID TAILNET COMPTE)"
    LIST=(); LISTC=()
    local i
    for i in "${!NET_ID[@]}"; do
        LIST+=("$(printf '%s %-6s %-34s %s' "$( ((NET_ACT[i])) && echo ★ || echo ' ')" "${NET_ID[i]}" "${NET_TN[i]}" "${NET_ACC[i]}")")
        (( NET_ACT[i] )) && LISTC+=("$BO$G") || LISTC+=("$G")
    done
    list "${SELS[2]}" $((BH - 1))
}

body_switches() {
    LIST=(); LISTC=()
    local i
    for i in "${!SW_KEYS[@]}"; do
        LIST+=("$(printf '%s  %-28s %s' "$([[ ${SWV[i]} == true ]] && echo '[■ ON ]' || echo '[□ off]')" "${SW_KEYS[i]}" "${SW_DESC[i]}")")
        [[ ${SWV[i]} == true ]] && LISTC+=("$G") || LISTC+=("$GD")
    done
    list "${SELS[3]}" "$BH"
}

exit_options() { # EXO_IP[] / LIST pour l'onglet exit node
    EXO_IP=(""); LIST=("$( [[ -z $EXIT_CUR ]] && echo '◉' || echo '○') Aucun (trafic direct)"); LISTC=("$G")
    local p ip host os on ex exo
    for p in "${PEERS[@]}"; do
        IFS=$'\t' read -r ip host os on ex exo _ <<<"$p"
        (( exo )) || continue
        EXO_IP+=("$ip")
        LIST+=("$(printf '%s %-20s %-16s %-8s %s' "$( ((ex)) && echo ◉ || echo ○)" "$host" "$ip" "$os" "$( ((on)) && echo en-ligne || echo hors-ligne)")")
        (( on )) && LISTC+=("$G") || LISTC+=("$GD")
    done
}
body_exit() {
    exit_options
    (( ${#EXO_IP[@]} == 1 )) && addp "$GD" "   (aucun exit node proposé sur ce tailnet — touche s : suggestion)" || addp "$GD" "   Exit nodes du tailnet :"
    list "${SELS[4]}" $((BH - 1))
}

body_outils() { LIST=("${TOOLS[@]}"); LISTC=(); list "${SELS[5]}" "$BH"; }

HELP=(
 "r rafraîchir · u up/down · q quitter"
 "Entrée détails · p ping · i ping ICMP · s ssh · e exit node · f envoyer fichier · w whois · c copier IP"
 "Entrée basculer sur ce réseau · a ajouter un compte · x supprimer"
 "Espace/Entrée basculer le switch (appliqué immédiatement)"
 "Entrée activer · s suggestion d'exit node"
 "Entrée lancer l'outil"
)

draw() {
    LINES=$(tput lines); COLS=$(tput cols)
    FRAME=()
    local i t top
    if (( LINES >= 30 && COLS >= 72 )); then
        for t in "${LOGO[@]}"; do add "$BO$G  $t$R"; done
        add "$GD  $(printf '%*s' 50 '')[ TUI ]"
    else add "$BO$G  ▓▓ TAILSCALE ▓▓  $GD[ TUI ]"; fi
    hr "$TOT_RX"; local d=$HR; hr "$TOT_TX"
    addp "$SEL" " $(date +%T) │ $( [[ $STATE == Running ]] && echo ● || echo ○) $STATE │ $HOST │ $IP4 │ réseau: $TAILNET │ exit: $EXIT_NAME │ ↓$d/s ↑$HR/s"
    local tabs=""
    for i in "${!TABS[@]}"; do
        if (( i == TAB )); then tabs+="$SEL $((i+1)) ${TABS[i]} $R "; else tabs+="$GD $((i+1))$G ${TABS[i]} "; fi
    done
    add "$tabs"
    printf -v t '%*s' "$COLS" ''; add "$GL${t// /─}"
    top=${#FRAME[@]}; BH=$(( LINES - top - 2 ))
    count_items; (( SELS[TAB] >= N )) && SELS[TAB]=$(( N > 0 ? N - 1 : 0 ))
    case $TAB in
        0) body_dashboard;; 1) body_machines;; 2) body_reseaux;;
        3) body_switches;; 4) body_exit;; 5) body_outils;;
    esac
    while (( ${#FRAME[@]} < LINES - 2 )); do add ""; done
    FRAME=("${FRAME[@]:0:LINES-2}")
    (( SECONDS - TOAST_T < 5 )) && addp "$BO$G" " $TOAST" || add ""
    addp "$GD" " ←→/Tab/1-6 onglets · ↑↓ naviguer · ${HELP[TAB]}"
    local s="$R"
    for i in "${!FRAME[@]}"; do s+="$E[$((i+1));1H$R${FRAME[i]}$R$E[K"; done
    printf '%s' "$s"
}

# --- Actions ---
sel_peer() { IFS=$'\t' read -r PIP PHOST _ <<<"${PEERS[SELS[1]]}"; [[ -n $PIP ]]; }

act_machines() {
    sel_peer || return
    case $K in
        enter|d) view_text "Détails $PHOST" "$(jq --arg ip "$PIP" '.Peer[] | select(.TailscaleIPs[0]==$ip)' <<<"$STATUS_JSON")";;
        p) view_cmd "ping $PHOST" "$TS" ping -c 10 "$PIP";;
        i) view_cmd "ping ICMP $PHOST" "$TS" ping --icmp -c 10 "$PIP";;
        w) view_cmd "whois $PHOST" "$TS" whois "$PIP";;
        e) do_set --exit-node="$PIP";;
        s) prompt "Utilisateur SSH pour $PHOST :" "$USER" && fg_cmd "$TS" ssh "$REPLY@$PHOST";;
        f) prompt "Fichier à envoyer à $PHOST :" "$HOME/" && { [[ -e $REPLY ]] && view_cmd "Taildrop → $PHOST" "$TS" file cp "$REPLY" "$PHOST:" || toast "✘ introuvable : $REPLY"; };;
        c) if command -v wl-copy >/dev/null; then printf '%s' "$PIP" | wl-copy; toast "✔ $PIP copiée"
           elif command -v xclip >/dev/null; then printf '%s' "$PIP" | xclip -sel clip; toast "✔ $PIP copiée"
           else toast "✘ ni wl-copy ni xclip — IP : $PIP"; fi;;
    esac
}

act_reseaux() {
    local i=${SELS[2]}
    case $K in
        enter|space) [[ -n ${NET_ID[i]} ]] || return
            (( NET_ACT[i] )) && { toast "Déjà sur ${NET_TN[i]}"; return; }
            toast "⟳ bascule vers ${NET_TN[i]}…"; draw
            local out; out=$(timeout 30 "$TS" switch "${NET_ID[i]}" 2>&1 </dev/null) && toast "✔ basculé sur ${NET_TN[i]}" || toast "✘ ${out%%$'\n'*}"
            while read -rsn1 -t 0.01; do :; done   # vide les touches tapées pendant l'attente
            LAST_MS=""; PRX=(); PTX=(); HIST=(); SELS[1]=0; SELS[4]=0; LR=-10;;
        a) fg_cmd "$TS" login --qr; LR=-10;;
        x) [[ -n ${NET_ID[i]} ]] && confirm "Supprimer le profil ${NET_TN[i]} (${NET_ID[i]}) de cette machine ?" &&
            view_cmd "switch --remove" "$TS" switch --remove "${NET_ID[i]}";;
    esac
}

act_switches() {
    [[ $K == enter || $K == space ]] || return
    local i=${SELS[3]} v=true
    [[ ${SWV[i]} == true ]] && v=false
    do_set "--${SW_KEYS[i]}=$v"
}

act_exit() {
    case $K in
        enter|space) exit_options; do_set --exit-node="${EXO_IP[SELS[4]]}";;
        s) view_cmd "exit-node suggest" "$TS" exit-node suggest;;
    esac
}

act_outils() {
    [[ $K == enter || $K == space ]] || return
    case ${SELS[5]} in
        0) view_cmd up "$TS" up;;
        1) confirm "Couper Tailscale ?" && view_cmd down "$TS" down;;
        2) fg_cmd "$TS" login --qr;;
        3) confirm "Logout du compte courant ?" && view_cmd logout "$TS" logout;;
        4) prompt "Nouveau hostname :" "$HOST" && do_set --hostname="$REPLY";;
        5) prompt "Subnets (virgules, ex 192.168.1.0/24) :" "${ROUTES/#-/}" && do_set --advertise-routes="$REPLY";;
        6) view_cmd netcheck "$TS" netcheck;;
        7) prompt "Cible (nom ou IP) :" && view_cmd "ping $REPLY" "$TS" ping -c 10 "$REPLY";;
        8) view_cmd "dns status" "$TS" dns status;;
        9) view_cmd "serve status" "$TS" serve status;;
        10) prompt "Dossier de destination :" "$HOME/Downloads" && view_cmd "file get" "$TS" file get "$REPLY";;
        11) view_cmd "lock status" "$TS" lock status;;
        12) view_cmd metrics "$TS" metrics print;;
        13) view_cmd ip "$TS" ip;;
        14) view_cmd status "$TS" status;;
        15) view_cmd version "$TS" version;;
        16) fg_cmd sudo "$TS" update;;
        17) view_cmd bugreport "$TS" bugreport;;
    esac
}

count_items() {
    case $TAB in 1) N=${#PEERS[@]};; 2) N=${#NET_ID[@]};; 3) N=${#SW_KEYS[@]};;
                 4) exit_options; N=${#EXO_IP[@]};; 5) N=${#TOOLS[@]};; *) N=0;; esac
}

# --- Boucle principale ---
term_on
refresh
while :; do
    (( SECONDS - LR >= 2 )) && refresh
    draw
    key 1 || continue
    count_items
    (( N > 0 && SELS[TAB] >= N )) && SELS[TAB]=$((N - 1))
    case $K in
        q) exit 0;;
        [1-6]) TAB=$((K - 1));;
        right|tab|l) TAB=$(( (TAB + 1) % 6 ));;
        left|h) TAB=$(( (TAB + 5) % 6 ));;
        up|k)   (( SELS[TAB] > 0 )) && (( SELS[TAB]-- ));;
        down|j) (( SELS[TAB] < N - 1 )) && (( SELS[TAB]++ ));;
        home)   SELS[TAB]=0;;
        end)    SELS[TAB]=$(( N > 0 ? N - 1 : 0 ));;
        r)      LR=-10; toast "⟳ rafraîchi";;
        u)      if [[ $STATE == Running ]]; then confirm "Couper Tailscale (down) ?" && view_cmd down "$TS" down
                else view_cmd up "$TS" up; fi;;
        *) case $TAB in 1) act_machines;; 2) act_reseaux;; 3) act_switches;; 4) act_exit;; 5) act_outils;; esac;;
    esac
done
