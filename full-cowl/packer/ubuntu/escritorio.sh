#!/bin/bash
# Escritorio de Ubuntu (variante minima), a prueba de cortes de SSH. DESDE EL 02/12/2026 ES SOLO UNA RED DE SEGURIDAD:
# el escritorio se instala ya en el instalador (late-commands de user-data, sobre el disco nuevo) y aqui se ve que ya
# esta y solo se remata. Si por lo que sea no estuviera, se instala como se explica abajo.
#
# Antes se instalaba con apt dentro de provision.sh, en la sesion SSH de Packer. Al actualizar systemd en mitad de la
# instalacion (01/12/2026, systemd 255.4-1ubuntu8.19) se corto esa sesion y Packer dio la base por fallida
# ("Script disconnected unexpectedly"). Ahora apt va en una unidad propia de systemd (no muere si se corta SSH) y este
# script solo la lanza y espera. Se puede ejecutar varias veces: Packer lo repite si se corta (max_retries) y la
# segunda vez ya no lanza nada, solo espera a que termine y mira el resultado.
#
# No se instala desde el instalador porque trae 'firefox' como recomendado (envoltorio del snap) y alli falla.
# Lubuntu y la ISO Desktop ya vienen con su escritorio y se saltan este paso.
set -u
[ "${DESKTOP:-}" = "true" ] || exit 0
grep -q '^ID=ubuntu' /etc/os-release || exit 0                  # Debian con escritorio usa debian/escritorio.sh
dpkg -s lubuntu-desktop >/dev/null 2>&1 && exit 0

UNIDAD=fc-escritorio
RC=/var/tmp/fc-escritorio.rc
LOG=/var/tmp/fc-escritorio.log

instalado() { dpkg-query -W -f='${Status}' ubuntu-desktop-minimal 2>/dev/null | grep -q 'install ok installed'; }
rematar() {
  rm -f /usr/local/sbin/fc-escritorio
  systemctl set-default graphical.target
  systemctl enable NetworkManager >/dev/null 2>&1 || true
  rm -f "$RC"
  echo "== Escritorio: listo =="
}

if [ ! -f "$RC" ] && ! systemctl is-active --quiet "$UNIDAD"; then
  if instalado; then rematar; exit 0; fi
  echo "== Escritorio: instalando ubuntu-desktop-minimal (tarda unos minutos) =="
  # Lo que hace la unidad, en un archivo aparte (sin lios de comillas). Al instalar el escritorio la maquina se
  # quedaba SIN RED a los ~2 min (02/12/2026, dos veces seguidas: Packer ni llegaba a la IP). Por eso, al acabar apt
  # se mira si hay red; si no, se intenta recuperar y, si tampoco, se reinicia: con el sistema ya actualizado la red
  # vuelve sola y Packer reconecta. El resultado queda en $RC (en /var/tmp, sobrevive al reinicio).
  cat > /usr/local/sbin/fc-escritorio <<FIN
#!/bin/bash
export DEBIAN_FRONTEND=noninteractive
{
  dpkg --configure -a
  apt-get update -y && apt-get install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold ubuntu-desktop-minimal firefox-
} >$LOG 2>&1
echo \$? > $RC
sync
con_red() { ip -4 route show default 2>/dev/null | grep -q default; }
sleep 5
if ! con_red; then
  echo "== Sin red tras instalar: se reinicia la red ==" >> $LOG
  systemctl restart systemd-networkd >/dev/null 2>&1; netplan apply >/dev/null 2>&1
  sleep 20
fi
if ! con_red; then
  echo "== Sigue sin red: se reinicia la maquina (Packer volvera a conectar) ==" >> $LOG
  sync; systemctl reboot
fi
FIN
  chmod 755 /usr/local/sbin/fc-escritorio
  rm -f "$LOG"
  # 'firefox-' = no instalar firefox en este paso (se instala aparte, en provision.sh, para que un fallo no rompa el
  # escritorio). dpkg --configure -a primero por si un intento anterior se quedo a medias.
  systemd-run --unit="$UNIDAD" --collect /usr/local/sbin/fc-escritorio
  sleep 3
else
  echo "== Escritorio: la instalacion ya estaba en marcha o hecha (la conexion se habia cortado); comprobando =="
fi

# Esperar (como mucho 90 min) contando lo que hace, para que la conexion no se quede muda
# Ojo: al actualizarse systemd en caliente, systemctl falla un momento («disconnected from message bus») y parecia que
# la unidad habia terminado (02/12/2026). Solo se da por terminada si 3 veces seguidas no esta activa y no hay error.
NO=0
for i in $(seq 1 540); do
  [ -f "$RC" ] && break
  ESTADO=$(systemctl is-active "$UNIDAD" 2>/dev/null)
  case "$ESTADO" in
    active|activating|reloading|deactivating) NO=0 ;;
    *) NO=$((NO + 1)); [ "$NO" -ge 3 ] && break ;;
  esac
  if [ $((i % 6)) -eq 0 ]; then echo "   ...$(tail -n 1 "$LOG" 2>/dev/null | cut -c1-100)"; fi
  sleep 10
done

if [ ! -f "$RC" ]; then
  echo "ERROR: la instalacion del escritorio termino sin resultado. Ultimas lineas:"; tail -n 20 "$LOG" 2>/dev/null
  exit 1
fi
CODIGO=$(cat "$RC")
if [ "$CODIGO" != "0" ] || ! instalado; then
  echo "ERROR: fallo la instalacion del escritorio (codigo $CODIGO). Ultimas lineas:"; tail -n 20 "$LOG" 2>/dev/null
  rm -f "$RC"          # asi, si Packer lo reintenta, se vuelve a lanzar
  exit 1
fi
rematar
