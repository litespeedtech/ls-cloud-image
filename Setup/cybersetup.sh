#!/bin/bash
# /********************************************************************
# LiteSpeed CyberPanel setup Script
# @Author:   LiteSpeed Technologies, Inc. (https://www.litespeedtech.com)
# @Version: 1.0.3
# *********************************************************************/
Sudo_Test=$(set)
NOWPATH=$(pwd)

echoY() {
    echo -e "\033[38;5;148m${1}\033[39m"
}
echoG() {
    echo -e "\033[38;5;71m${1}\033[39m"
}
echoR()
{
    echo -e "\033[38;5;203m${1}\033[39m"
}

providerck()
{
    if [ -e /sys/devices/virtual/dmi/id/product_uuid ] && [[ "$(sudo cat /sys/devices/virtual/dmi/id/product_uuid | cut -c 1-3)" =~ (EC2|ec2) ]]; then 
        PROVIDER='aws'
    elif [ "$(dmidecode -s bios-vendor)" = 'Google' ];then
        PROVIDER='google'      
    elif [ "$(dmidecode -s bios-vendor)" = 'DigitalOcean' ];then
        PROVIDER='do'
    elif [ "$(dmidecode -s bios-vendor)" = 'Vultr' ];then
        PROVIDER='vultr'             
    elif [ "$(dmidecode -s system-product-name | cut -c 1-7)" = 'Alibaba' ];then
        PROVIDER='aliyun'
    elif [ "$(dmidecode -s system-manufacturer)" = 'Microsoft Corporation' ];then    
        PROVIDER='azure'
    elif [ -e /etc/oracle-cloud-agent/ ]; then
        PROVIDER='oracle'        
    else
        PROVIDER='undefined'  
    fi
}

check_root()
{
    echoG "Checking root privileges..."
    if echo "$Sudo_Test" | grep SUDO >/dev/null; then
        echoR "You are using SUDO , please run as root user..."
        echo -e "\nIf you don't have direct access to root user, please run \e[31msudo su -\e[39m command (do NOT miss the \e[31m-\e[39m at end or it will fail) and then run installation command again."
        exit 1
    fi

    if [[ $(id -u) != 0 ]] >/dev/null; then
        echoR "You must run on root user to install CyberPanel or run following command: (do NOT miss the quotes)"
        echo -e "\e[31msudo su -c \"sh <(curl https://cyberpanel.sh || wget -O - https://cyberpanel.sh)\"\e[39m"
        exit 1
    else
        echoG "Runing script with root user"
    fi
}

check_os()
{
    if [ -f /etc/redhat-release ] ; then
        OSVER=$(cat /etc/redhat-release | awk '{print substr($4,1,1)}')
        OSNAME=centos
    elif [ -f /etc/lsb-release ] ; then
        OSNAME=ubuntu    
    elif [ -f /etc/debian_version ] ; then
        OSNAME=debian
    fi         
}

upgrade() {
    echoG 'Updating system'
    if [ "${OSNAME}" = 'ubuntu' ] || [ "${OSNAME}" = 'debian' ]; then 
        apt-get update > /dev/null 2>&1
        echo -ne '#####                     (33%)\r'
        DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' upgrade > /dev/null 2>&1
        echo -ne '#############             (66%)\r'
        DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' dist-upgrade > /dev/null 2>&1
        echo -ne '####################      (99%)\r'
        apt-get clean > /dev/null 2>&1
        apt-get autoclean > /dev/null 2>&1
        echo -ne '#######################   (100%)\r'
    else
        echo -ne '#                         (5%)\r'
        yum update -y > /dev/null 2>&1
        echo -ne '#######################   (100%)\r'
    fi  
    echoG 'Finish Update'  
}

install_basic_pkg(){
    if [ "${OSNAME}" = 'centos' ]; then 
        yum -y install wget > /dev/null 2>&1
    else  
        apt-get -y install wget> /dev/null 2>&1
    fi
}

install_cyberpanel(){
    echoG 'Installing CyberPanel'
    ### The 1 1 will auto answer the prompt to install CyberPanel and OpenLiteSpeed
    ### and then accept the default values for the rest of the questions.     
    cd /opt/; wget -q https://cyberpanel.net/install.sh
    if ! grep -Eq '^[[:space:]]*\./cyberpanel\.sh[[:space:]]+\$@([[:space:]]|$)' install.sh; then
        echoR 'Could not find the expected CyberPanel launch command in install.sh'
        exit 1
    fi
    if ! awk '
        /^[[:space:]]*\.\/cyberpanel\.sh[[:space:]]+\$@([[:space:]]|$)/ {
            print "sed -i \047/^[[:space:]]*if ! timeout 3 telnet / { /<\\/dev\\/null/! s/25[[:space:]]*|/25 <\\/dev\\/null |/; }\047 cyberpanel.sh"
        }
        { print }
    ' install.sh > install.sh.patched || ! mv install.sh.patched install.sh; then
        echoR 'Could not patch install.sh to prevent the port 25 check from hanging'
        rm -f install.sh.patched
        exit 1
    fi
    chmod +x install.sh
    printf "%s\n" 1 1 | bash install.sh
    echoG 'Finish CyberPanel'
    rm -rf cyberpanel cyberpanel.sh install.sh requirements.txt
}   

install_ufw(){
    if [ ${PROVIDER} = 'do' ]; then
        apt-get -y install ufw > /dev/null 2>&1
        ufw --force enable
        ufw default allow incoming
    fi
}

fix_firewalld_boot_order(){
    local override='/etc/systemd/system/firewalld.service'
    local stock=''
    local ci_before=''
    local fw_before=''
    local fw_wants=''
    local candidate

    if ! command -v systemctl >/dev/null 2>&1; then
        return 0
    fi

    ci_before="$(systemctl show -p Before --value cloud-init-network.service 2>/dev/null)"
    if [[ " $ci_before " != *' sysinit.target '* ]]; then
        return 0
    fi

    fw_before="$(systemctl show -p Before --value firewalld.service 2>/dev/null)"
    fw_wants="$(systemctl show -p Wants --value firewalld.service 2>/dev/null)"
    if [[ " $fw_before $fw_wants " != *' network-pre.target '* ]]; then
        echoG 'firewalld boot order is already fixed or does not need a fix'
        return 0
    fi

    # Preserve any existing local unit; it may contain administrator changes.
    if [[ -e "$override" ]]; then
        echoY "$override exists and still references network-pre.target; leaving it unchanged"
        return 0
    fi

    for candidate in /usr/lib/systemd/system/firewalld.service /lib/systemd/system/firewalld.service; do
        if [[ -f "$candidate" ]]; then
            stock="$candidate"
            break
        fi
    done
    if [[ -z "$stock" ]] || ! grep -qxE '(Before|Wants)=network-pre\.target' "$stock"; then
        echoG 'Packaged firewalld.service has no matching boot-order rule; skipping'
        return 0
    fi

    # Match CyberPanel PR #2027: install a local copy without these two entries.
    # Never edit the package-owned unit, and avoid installing an incomplete copy.
    if ! {
        echo '# LiteSpeed CyberPanel: firewalld boot-order fix for cloud-init-network.service'
        grep -vxE '(Before|Wants)=network-pre\.target' "$stock"
        [[ $? -le 1 ]]
    } 2>/dev/null >"$override.tmp" ||
        ! grep -q '^ExecStart=' "$override.tmp" 2>/dev/null ||
        ! mv "$override.tmp" "$override" 2>/dev/null; then
        rm -f "$override.tmp"
        echoY 'Could not install the firewalld boot-order override'
        return 0
    fi

    systemctl daemon-reload >/dev/null 2>&1
    echoG "Installed $override without Before=/Wants=network-pre.target"
}

rm_agpl_pkg(){
    local RAINLOOP_PATH='/usr/local/CyberCP/public/rainloop'
    if [ -e ${RAINLOOP_PATH} ]; then
        rm -rf ${RAINLOOP_PATH}
    fi
    if [ "${OSNAME}" = 'ubuntu' ] || [ "${OSNAME}" = 'debian' ]; then
        apt remove ghostscript unattended-upgrades -y
    else
        yum remove ghostscript -y
    fi
}

rm_imagick_pkg(){
    if [ "${OSNAME}" = 'ubuntu' ] && [ "${PROVIDER}" = 'azure' ]; then
        apt-get purge -y 'lsphp*-imagick' || true
        pkgs=$(dpkg-query -W -f='${binary:Package}\n' 2>/dev/null \
            | grep -E '^(imagemagick|imagick|libmagick)' || true)
        if [ -n "$pkgs" ]; then
            apt-get purge -y $pkgs
        fi
        apt-get autoremove --purge -y
    fi    
}

disable_smtp_tls(){
    if [ "${OSNAME}" = 'ubuntu' ] && [ "${PROVIDER}" = 'azure' ]; then
        sudo postconf -e 'smtpd_tls_protocols = >=TLSv1.2'
        sudo postconf -e 'smtpd_tls_mandatory_protocols = >=TLSv1.2'
        sudo systemctl reload postfix
    fi    
}

special_fstab(){
    if [ "${PROVIDER}" = 'vultr' ]; then 
        sed -ie '/tmp/ s/^#*/#/' /etc/fstab
    fi    
}

rmdummy(){
    rm -f ${NOWPATH}/cyberpanel.sh
    rm -rf ${NOWPATH}/install*
    rm -rf /usr/local/CyberCP/.idea/
    rm -f /etc/profile.d/cyberpanel.sh
}    

main(){
    START_TIME="$(date -u +%s)"
    check_root
    check_os
    providerck
    upgrade
    install_basic_pkg
    install_cyberpanel
    install_ufw
    fix_firewalld_boot_order
    rm_agpl_pkg
    rm_imagick_pkg
    disable_smtp_tls
    special_fstab
    rmdummy
    END_TIME="$(date -u +%s)"
    ELAPSED="$((${END_TIME}-${START_TIME}))"
    echoY "***Total of ${ELAPSED} seconds to finish process***"
}

main
exit 0

