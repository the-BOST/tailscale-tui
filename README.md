# tailscale-tui

Interface terminal temps réel pour piloter Tailscale sans retenir les commandes. Passe d'un réseau (tailnet / compte) à un autre en une seule touche depuis l'onglet Réseaux. Un seul script bash, rafraîchi toutes les 2 s.

![Demo](screenshots/demo.png)

## Installation

Prérequis : `bash` 4.3+, `tailscale` 1.66+ (les versions plus anciennes marchent sans certains switches ni `exit-node suggest`), `jq`, `sudo`. Optionnel : `wl-copy` ou `xclip` pour copier une IP.

```bash
sudo apt install jq            # ou : dnf install jq / pacman -S jq
git clone https://github.com/the-BOST/tailscale-tui
cd tailscale-tui
chmod +x tailscale-tui.sh
./tailscale-tui.sh             # se relance seul avec sudo (requis par tailscale switch)
```

![Machines](screenshots/machines.png)

## Commandes

| Commande | Description |
|---|---|
| `←→` / `Tab` / `1-6` | Changer d'onglet |
| `↑↓` / `j k` / `Début` `Fin` | Naviguer dans la liste |
| `r` / `u` / `q` | Rafraîchir / up-down / quitter |
| **1 Dashboard** | État de la machine, IP, tailnet, compte, exit node, débit (sparkline), switches |
| **2 Machines** | `Entrée` détails · `p` ping · `i` ping ICMP · `s` SSH · `w` whois · `e` exit node · `f` Taildrop · `c` copier l'IP |
| **3 Réseaux** | `Entrée` basculer de tailnet/compte · `a` ajouter un compte (QR) · `x` supprimer un profil |
| **4 Switches** | `Espace` basculer `accept-routes`, `accept-dns`, `shields-up`, `ssh`, `webclient`, LAN access, exit node, auto-update |
| **5 Exit node** | `Entrée` choisir / retirer un exit node · `s` suggestion |
| **6 Outils** | up/down, login/logout, hostname, subnet routes, netcheck, DNS, serve/funnel, Taildrop, lock, métriques, update, bugreport |

## Compatibilité

| OS / Appareil | Version | Supporté |
|---|---|---|
| Debian, Ubuntu, Mint, Fedora, Arch | bash 4.3+, GNU coreutils | ✅ |
| Autres Linux | bash 4.3+, GNU coreutils | ✅ |
| WSL2 (Tailscale installé dans WSL) | — | ✅ |
| macOS | bash 3.2, `date` BSD | ❌ |
| Windows natif | — | ❌ |

Terminal 24 bits conseillé (Kitty, Alacritty, GNOME Terminal, Konsole, Windows Terminal…). Le logo s'affiche à partir de 72×30.

## Licence

MIT — voir [LICENSE](LICENSE). Projet indépendant, non affilié à Tailscale Inc.
