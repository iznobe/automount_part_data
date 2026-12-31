#!/bin/bash
# Licence Beerware (Rév. 42) - Original par <iznobe@forum.ubuntu-fr.org>

# Arguments reçus depuis l'interface graphique :
# $1 = MountDir (/mnt, /media, /run/media)
# $2 = Part (/dev/sdXY)
# $3 = newLabel (étiquette)
# $4 = deplace (true/false)
# $5 = mode_integration (1=XDG, 2=Liens, 3=Les deux)
# $6 = force_overwrite (true/false)
# $7 = do_change (true/false)

MountDir="$1"
Part="$2"
newLabel="$3"
deplace="$4"
mode_integration="$5"
force_overwrite="$6"
do_change="$7"

err() { echo "[ERREUR] $*" >&2; echo "Erreur : $*" >> "$log"; }
info() { echo "[INFO] $*"; echo "Info : $*" >> "$log"; }

sav_file() {
  test -f "$1" || return 0
  if "$do_change"; then
    info "Sauvegarde de « $1 » en « $1.BaK$now_time »"
    if test "$2" = "u"; then sudo -u "$TARGET_USER" cp -v "$1" "$1.BaK$now_time"
    else cp -v "$1" "$1.BaK$now_time"; fi
  fi
}

log_file() {
  test -f "$1" || return 0
  if "$do_change"; then
    test "$2" = "a" && sudo -u "$TARGET_USER" echo -e "$1 APRES modifications :" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
    test "$2" = "b" && sudo -u "$TARGET_USER" echo -e "$1 AVANT modifications :" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
    sudo -u "$TARGET_USER" cat -n "$1" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
  fi
}

delMountPoints() {
  local rgx="^(/mnt/|/media/|/run/media/).+$"
  declare -n parts=$1
  for part in "${parts[@]}"; do
    test "$1" = 'mountedParts' && umount -v "$part"
    if test -d "$part" && [[ $part =~ $rgx ]]; then rmdir -v "$part"; fi
    mapfile -t numLines < <(grep -En "$part"[[:space:]] /etc/fstab | cut -d ":" -f 1 | sort -rn)
    for n in "${numLines[@]}"; do sed -i "${n}d" /etc/fstab; done
  done
}

urlencode() {
  local LANG=C i c e=''
  for ((i=0;i<${#1};i++)); do
    c=${1:$i:1}
    [[ "$c" =~ [a-zA-Z0-9\.\~\_\-] ]] || printf -v c '%%%02X' "'$c"
    e+="$c"
  done
  echo "$e"
}

if ((UID != 0)); then
  err "Ce script doit être exécuté en tant que root."
  exit 1
fi

LC_ALL=C
TARGET_USER="${SUDO_USER:-$(id -nu "$PKEXEC_UID")}"
TARGET_UID=$(id -u "$TARGET_USER")
TARGET_GID=$(id -g "$TARGET_USER")
home="/home/$TARGET_USER"
now_time=$(date +"-%d-%m-%Y-%H-%M-%S")
log="$home/automount.log$now_time"

if "$do_change"; then
  sudo -u "$TARGET_USER" echo -e "$now_time" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
  sudo -u "$TARGET_USER" echo -e "home au depart :" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
  sudo -u "$TARGET_USER" ls -l "$home" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
fi

PartFstype=$(lsblk -no fstype "$Part")
PartPlug=$(lsblk -no hotplug "$Part")
PartLabel=$(lsblk -no label "$Part")

info "Démarrage pour $Part ($PartFstype) -> $MountDir/$newLabel (Mode réel : $do_change)"

sav_file "/etc/fstab"
log_file "/etc/fstab" "b"

if "$force_overwrite" && "$do_change"; then
  info "Nettoyage des anciennes entrées fstab/montages..."
  mapfile -t mountedParts < <(grep -E "$Part"[[:space:]] /etc/mtab | cut -d ' ' -f 2)
  mapfile -t unmountedParts < <(awk '/^(LABEL=|\/dev\/disk\/by-label\/)'"$PartLabel"'([[:space:]])/{print $2}' /etc/fstab)
  delMountPoints mountedParts
  delMountPoints unmountedParts
  sed -i "/$(lsblk -no uuid "$Part")/d" /etc/fstab
  sleep 1
fi

if "$do_change"; then
  info "Application de l'étiquette $newLabel..."
  case "$PartFstype" in
    ext[2-4]) e2label "$Part" "$newLabel" ;;
    btrfs) btrfs filesystem label "$Part" "$newLabel" ;;
    exfat) exfatlabel "$Part" "$newLabel" ;;
    udf) udflabel "$Part" "$newLabel" ;;
    ntfs) ntfslabel "$Part" "$newLabel" ;;
  esac

  info "Ajout dans /etc/fstab..."
  if [[ $PartFstype == ntfs || $PartFstype == "udf" || $PartFstype == "exfat" ]]; then
    opts="defaults,x-gvfs-show,uid=$TARGET_UID,gid=$TARGET_GID"
    ((PartPlug != 0)) && opts="defaults,nofail,x-systemd.device-timeout=1,x-gvfs-show,uid=$TARGET_UID,gid=$TARGET_GID"
    echo "LABEL=$newLabel $MountDir/$newLabel auto $opts" | tee -a /etc/fstab | tee -a "$log"
  else
    opts="defaults"
    ((PartPlug != 0)) && opts="defaults,nofail,x-systemd.device-timeout=1"
    echo "LABEL=$newLabel $MountDir/$newLabel $PartFstype $opts" | tee -a /etc/fstab | tee -a "$log"
  fi

  log_file "/etc/fstab" "a"

  part_data_path="$MountDir/$newLabel"
  if ! mkdir -pv "$part_data_path" && chown -hc root: "$part_data_path" && chmod -c 755 "$part_data_path"; then
    err "Échec lors de la création du dossier point de montage $part_data_path"
    exit 3
  fi

  if ! mount -a || test -z "$(grep -E ^LABEL="$newLabel"[[:space:]] /etc/fstab)"; then
    err "Échec du montage ! Restauration de /etc/fstab..."
    mv -v "/etc/fstab.BaK$now_time" /etc/fstab
    systemctl daemon-reload
    sleep 1
    umount -v "$part_data_path"
    rmdir -v "$part_data_path"
    exit 3
  fi

  systemctl daemon-reload

  part_data_user_dir="$part_data_path/$TARGET_USER-$newLabel"
  if ! mkdir -pv "$part_data_user_dir" && chown -hc "$TARGET_USER": "$part_data_user_dir"; then
    err "Échec lors de la création du dossier utilisateur $part_data_user_dir"
    exit 3
  fi

  trash_user_dir="$part_data_path/.Trash-$TARGET_UID"
  if mkdir -pv "$trash_user_dir" && chown -hc "$TARGET_USER:" "$trash_user_dir" && chmod -c 700 "$trash_user_dir"; then
    info "Création de la corbeille réussie : $trash_user_dir"
  else
    err "Échec lors de la création de la corbeille $trash_user_dir"
    exit 4
  fi
else
  part_data_user_dir="$MountDir/$newLabel/$TARGET_USER-$newLabel"
  info "[SIMULATION] Montage simulé sur $part_data_user_dir"
fi

xdg_conf_file="$home/.config/user-dirs.dirs"
sav_file "$xdg_conf_file" "u"
log_file "$xdg_conf_file" "b"
gnome_book_file="$home/.config/gtk-3.0/bookmarks"
sav_file "$gnome_book_file" "u"
log_file "$gnome_book_file" "b"
qt_book_file="$home/.local/share/user-places.xbel"
sav_file "$qt_book_file" "u"
log_file "$qt_book_file" "b"

dir_tab=()
if "$deplace"; then
  info "Déplacement des dossiers..."
  for elem in "$home"/*; do
    if test -d "$elem"; then
      dir_name=${elem##*/}
      if [[ "$dir_name" =~ ^\. ]] || test "$dir_name" = "snap" -o "$dir_name" = "thunderbird.tmp"; then
        info "Dossier système ignoré : $dir_name"
        continue
      fi
      if test -L "$elem"; then
        info "Lien symbolique ignoré : $dir_name"
        continue
      fi
      dir_tab+=( "$dir_name" )
      info "Déplacement de « $dir_name » en cours..."
      if "$do_change"; then
        sudo -u "$TARGET_USER" mv "$elem" "$part_data_user_dir" || { err "Copie non effectuée pour $dir_name"; exit 1; }
      fi
    fi
  done
else
  info "Récupération des dossiers déjà présents sur la partition cible..."
  for elem in "$part_data_user_dir"/*; do
    if test -d "$elem"; then
      dir_name=${elem##*/}
      dir_tab+=( "$dir_name" )
      if test \( "$mode_integration" = "2" -o "$mode_integration" = "3" \) -a -d "$home/$dir_name" -a ! -L "$home/$dir_name"; then
        if "$do_change"; then
          sudo -u "$TARGET_USER" rmdir "$home/$dir_name" 2>/dev/null || info "Attention : $home/$dir_name n'est pas vide."
        fi
      fi
    fi
  done
fi

if test "$mode_integration" = "2" -o "$mode_integration" = "3"; then
  info "Création des liens symboliques..."
  for dir_name in "${dir_tab[@]}"; do
    if test -L "$home/$dir_name"; then
      info "Suppression de l'ancien lien symbolique « $home/$dir_name »..."
      "$do_change" && sudo -u "$TARGET_USER" unlink "$home/$dir_name"
    fi
    if test ! -e "$home/$dir_name"; then
      "$do_change" && sudo -u "$TARGET_USER" ln -sn "$part_data_user_dir/$dir_name" "$home/$dir_name"
    else
      err "Impossible de créer le lien « $home/$dir_name » : un vrai dossier non vide ou un fichier existe déjà !"
    fi
  done
fi

if test "$mode_integration" = "1" -o "$mode_integration" = "3"; then
  info "Modification des variables XDG et des marque-pages..."
  for dir_name in "${dir_tab[@]}"; do
    enco_dir=$(urlencode "$dir_name")
    if test -f "$xdg_conf_file"; then
      xdg_var_name="$(awk -F'[="]' -v pattern="$dir_name" '/^XDG/ && $3 ~ pattern {sub(/XDG_/,"",$1); sub(/_DIR/,"",$1); print $1}' "$xdg_conf_file")"
      mapfile -t numLines < <(grep -En "/$dir_name\"([[:space:]]|$)" "$xdg_conf_file" | cut -d ":" -f 1 | sort -rn)
      for num in "${numLines[@]}"; do
        "$do_change" && sudo -u "$TARGET_USER" sed -i "${num}d" "$xdg_conf_file"
      done
      if test -n "$xdg_var_name"; then
        info "Variable XDG mise à jour : $xdg_var_name => $part_data_user_dir/$dir_name"
        "$do_change" && sudo -u "$TARGET_USER" xdg-user-dirs-update --set "$xdg_var_name" "$part_data_user_dir/$dir_name"
      fi
    fi

    if test -f "$gnome_book_file"; then
      mapfile -t numLines < <(grep -En "/$enco_dir([[:space:]]|$)" "$gnome_book_file" | cut -d ":" -f 1 | sort -rn)
      for num in "${numLines[@]}"; do
        "$do_change" && sudo -u "$TARGET_USER" sed -i "${num}d" "$gnome_book_file"
      done
      "$do_change" && sudo -u "$TARGET_USER" echo "file://$part_data_user_dir/$enco_dir $dir_name" | sudo -u "$TARGET_USER" tee -a "$gnome_book_file" > /dev/null
    fi

    if test -f "$qt_book_file"; then
      if ! dpkg-query -f '${binary:Package}\n' -W "xmlstarlet" &>/dev/null; then
        apt-get install -qq -y "xmlstarlet"
      fi
      if grep -q "$home/$enco_dir" "$qt_book_file"; then
        "$do_change" && sudo -u "$SUDO_USER" xmlstarlet ed -L -N xmlns:bookmark='http://freedesktop.org' -u "//bookmark[@href='file://$home/$enco_dir']/@href" -v "file://$part_data_user_dir/$enco_dir" "$qt_book_file"
      fi
    fi
  done
fi

test -f "$gnome_book_file" && "$do_change" && sudo -u "$TARGET_USER" sort -t' ' -k 2 -d "$gnome_book_file" -o "$gnome_book_file"
log_file "$xdg_conf_file" "a"
log_file "$gnome_book_file" "a"
log_file "$qt_book_file" "a"

if "$do_change"; then
  sudo -u "$TARGET_USER" echo -e "état du home APRES modifs :" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
  sudo -u "$TARGET_USER" ls -l "$home" | sudo -u "$TARGET_USER" tee -a "$log" > /dev/null
  info "Journal complet enregistré dans : $log"
fi
info "TERMINÉ AVEC SUCCÈS ! Relancez votre session graphique ou redémarrez l'ordinateur."
info "Nouveau dossier de sauvegarde des données : $part_data_user_dir"
