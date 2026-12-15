#!/bin/bash
# /********************************************************************
# LiteSpeed domain setup Script
# @Author:   LiteSpeed Technologies, Inc. (https://www.litespeedtech.com)
# *********************************************************************/
DOMAIN=''
WWW_DOMAIN=''
DOCHM='/var/www/html'
WPPATH='/var/www/html.old'
LSDIR='/usr/local/lsws'
WEBCF="${LSDIR}/conf/httpd_config.conf"
if [ -e "${LSDIR}/conf/vhosts/wordpress/vhconf.conf" ]; then
    VHNAME='wordpress'
elif [ -e "${LSDIR}/conf/vhosts/classicpress/vhconf.conf" ]; then
    VHNAME='classicpress'
elif [ -e "${LSDIR}/conf/vhosts/joomla/vhconf.conf" ]; then
    VHNAME='joomla'   
elif [ -e "${LSDIR}/conf/vhosts/drupal/vhconf.conf" ]; then
    VHNAME='drupal'  
    DOCHM='/var/www/html/web'
else
    VHNAME='Example'
    DOCHM="${LSDIR}/${VHNAME}/html"
fi
LSVHCFPATH="${LSDIR}/conf/vhosts/${VHNAME}/vhconf.conf"
if [ ! -f "${WPPATH}/wp-includes/version.php" ] && [ -f "${DOCHM}/wp-includes/version.php" ]; then
    WPPATH="${DOCHM}"
fi
UPDATELIST='/var/lib/update-notifier/updates-available'
BOTCRON='/etc/cron.d/certbot'
WWW='FALSE'
UPDATE='TRUE'
OSNAME=''
DOMAIN_SETUP_SKIPPED='FALSE'
WP_INSTALL_DEFERRED='FALSE'
PENDING_SETUP_FILE='/var/lib/ls-cloud-image/wpdomainsetup.pending'

echoY() {
    echo -e "\033[38;5;148m${1}\033[39m"
}
echoG() {
    echo -e "\033[38;5;71m${1}\033[39m"
}

echoB(){
    echo -e "\033[1;34m${1}\033[0m"
}

check_os(){
    if [ -f /etc/redhat-release ] ; then
        OSNAME=centos
        OSVER=$(cat /etc/redhat-release | awk '{print substr($4,1,1)}')
        BOTCRON='/etc/crontab'
    elif [ -f /etc/lsb-release ] ; then
        OSNAME=ubuntu    
    elif [ -f /etc/debian_version ] ; then
        OSNAME=debian
    fi         
}

providerck()
{
    if [ -e /sys/devices/virtual/dmi/id/product_uuid ] && [[ "$(sudo cat /sys/devices/virtual/dmi/id/product_uuid | cut -c 1-3)" =~ (EC2|ec2) ]]; then 
        PROVIDER='aws'
    elif [ -d /proc/vz/ ]; then
        PROVIDER='vm'
    elif [ "$(dmidecode -s bios-vendor)" = 'Google' ];then
        PROVIDER='google'      
    elif [ "$(dmidecode -s bios-vendor)" = 'DigitalOcean' ];then
        PROVIDER='do'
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

get_ip()
{
    if [ ${PROVIDER} = 'vm' ]; then 
        MY_IP=$(curl -s http://checkip.amazonaws.com || printf "0.0.0.0") 
    elif [ ${PROVIDER} = 'aws' ]; then 
        MY_IP=$(curl -s http://169.254.169.254/latest/meta-data/public-ipv4) 
    elif [ ${PROVIDER} = 'google' ]; then 
        MY_IP=$(curl -s -H "Metadata-Flavor: Google" \
        http://metadata/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip)    
    elif [ ${PROVIDER} = 'aliyun' ]; then
        MY_IP=$(curl -s http://100.100.100.200/latest/meta-data/eipv4)   
    elif [ "$(dmidecode -s system-manufacturer)" = 'Microsoft Corporation' ];then    
        MY_IP=$(curl -s http://checkip.amazonaws.com || printf "0.0.0.0")    
    else
        MY_IP=$(curl -s http://checkip.amazonaws.com || printf "0.0.0.0") 
  fi    
}

gcp_sudo(){
    if [ "${PROVIDER}" = 'google' ]; then
        printf "%s"   "Do you wish to keep root shell? [y/N] "
        read TMP_YN
        if [[ "${TMP_YN}" =~ ^(y|Y) ]]; then
            exec sudo -i
        fi        
    fi
}

domainhelp(){
    echoB "To visit your apps by domain instead of IP, please enter a valid domain."
    echoB "If you don't have one yet, you may cancel this process by pressing CTRL+C and continuing to SSH."
    echoB "This prompt will open again the next time you log in, and will continue to do so until you finish the setup."
    echoB "Make sure the domain's DNS record has been properly pointed to this server."
    echo -e "Enter the root domain only, then the system will add both the root domain and the www domain for you."
}

restart_lsws(){
    ${LSDIR}/bin/lswsctrl stop >/dev/null 2>&1
    systemctl stop lsws >/dev/null 2>&1
    systemctl start lsws >/dev/null 2>&1    
}   

domain_filter(){
    DOMAIN="${1}"
    DOMAIN="${DOMAIN#http://}"
    DOMAIN="${DOMAIN#https://}"
    DOMAIN="${DOMAIN#ftp://}"
    DOMAIN="${DOMAIN#scp://}"
    DOMAIN="${DOMAIN#scp://}"
    DOMAIN="${DOMAIN#sftp://}"
    DOMAIN=${DOMAIN%%/*}
}

domaininput(){
    printf "%s" "Your domain: "
    read DOMAIN
    if [ -z "${DOMAIN}" ] ; then
        echo -e "\nPlease input a valid domain\n"
        exit 1
    fi
    domain_filter ${DOMAIN}
    echo -e "The domain you put is: \e[31m${DOMAIN}\e[39m"
    printf "%s"  "Please verify it is correct. [y/N] "
}

duplicateck(){
    grep "${1}" ${2} >/dev/null 2>&1
}

listener_has_domain(){
    [ -f "${WEBCF}" ] || return 1
    awk -v vhost="${VHNAME}" -v domain="${1}" '
        $1 == "map" && $2 == vhost {
            for (i = 3; i <= NF; i++) {
                gsub(/,/, "", $i)
                if ($i == domain) found = 1
            }
        }
        END { exit !found }
    ' "${WEBCF}"
}

save_pending_wp_install(){
    install -d -m 700 "$(dirname "${PENDING_SETUP_FILE}")" || return 1
    (
        umask 077
        printf '%s\n' "${DOMAIN}" "${CERT_ISSUED}" "${DOMAIN_SETUP_SKIPPED}" "${WP_ADMIN_EMAIL}" > "${PENDING_SETUP_FILE}"
    )
}

load_pending_wp_install(){
    local -a pending_values
    mapfile -t pending_values < "${PENDING_SETUP_FILE}" || return 1
    DOMAIN="${pending_values[0]:-}"
    CERT_ISSUED="${pending_values[1]:-FALSE}"
    DOMAIN_SETUP_SKIPPED="${pending_values[2]:-FALSE}"
    WP_ADMIN_EMAIL="${pending_values[3]:-}"
    WP_INSTALL_DEFERRED='TRUE'
}

www_domain(){
    CHECK_WWW=$(echo ${1} | cut -c1-4)
    if [[ ${CHECK_WWW} == www. ]] ; then
        DOMAIN=$(echo ${1} | cut -c 5-)
    else
        DOMAIN=${1}
    fi
    WWW_DOMAIN="www.${DOMAIN}"
}

domainadd(){
    if listener_has_domain "${DOMAIN}"; then
        echoG "Domain ${DOMAIN} is already configured in the OpenLiteSpeed listener."
    else
        if [ ${PROVIDER} = 'do' ]; then
            sed -i 's|'${VHNAME}' '${MY_IP}'|'${VHNAME}' '${MY_IP}', '${DOMAIN}', '${WWW_DOMAIN}' |g' ${WEBCF}                    
        else
            sed -i 's|'${VHNAME}' \*|'${VHNAME}' \*, '${DOMAIN}', '${WWW_DOMAIN}' |g' ${WEBCF}
        fi
    fi
    restart_lsws
    wp_update_url "http://${DOMAIN}"
    echoG "\nDomain has been added into OpenLiteSpeed listener.\n"
}

wp_cli_installed(){
    command -v wp >/dev/null 2>&1 || return 1
    [ -f "${WPPATH}/wp-config.php" ] && wp --path="${WPPATH}" --allow-root core is-installed >/dev/null 2>&1
}

activate_wordpress_docroot(){
    if [ "${WPPATH}" != '/var/www/html.old' ]; then
        return 0
    fi
    if [ -e /var/www/html.land ]; then
        echo "Cannot activate WordPress: /var/www/html.land already exists."
        return 1
    fi
    if [ -d /var/www/html ]; then
        mv /var/www/html /var/www/html.land || return 1
    fi
    if ! mv /var/www/html.old /var/www/html; then
        if [ -d /var/www/html.land ] && [ ! -e /var/www/html ]; then
            mv /var/www/html.land /var/www/html
        fi
        return 1
    fi
    WPPATH='/var/www/html'
    restart_lsws
}

wp_update_url(){
    if wp_cli_installed; then
        wp --path="${WPPATH}" --allow-root --skip-plugins --skip-themes option update home "${1}" >/dev/null &&
        wp --path="${WPPATH}" --allow-root --skip-plugins --skip-themes option update siteurl "${1}" >/dev/null
        if [ ${?} != 0 ]; then
            echo "WordPress URL update failed. Please try again on your next SSH login."
            exit 1
        fi
    fi
}

domainverify(){
    curl -Is http://${DOMAIN}/ | grep -i 'LiteSpeed\|cloudflare' > /dev/null 2>&1
    if [ ${?} = 0 ]; then
        echoG "[OK] ${DOMAIN} is accessible."
        TYPE=1
        curl -Is http://${WWW_DOMAIN}/ | grep -i 'LiteSpeed\|cloudflare' > /dev/null 2>&1
        if [ ${?} = 0 ]; then
            echoG "[OK] ${WWW_DOMAIN} is accessible."
            TYPE=2
        else
            echo "${WWW_DOMAIN} is inaccessible." 
        fi        
    else
        echo "${DOMAIN} is inaccessible, please verify!"; exit 1
    fi
}

main_domain_setup(){
    DOMAIN_SETUP_SKIPPED='FALSE'
    printf "%s" "Would you like to set up a domain now? [Y/n] "
    read TMP_YN
    if [[ "${TMP_YN}" =~ ^(n|N) ]]; then
        DOMAIN_SETUP_SKIPPED='TRUE'
        echo "Skipping domain setup. WordPress can be installed with the server IP and the domain can be configured later."
        return 0
    fi
    domainhelp
    while true; do
        domaininput
        read TMP_YN
        if [[ "${TMP_YN}" =~ ^(y|Y) ]]; then
            www_domain ${DOMAIN}
            domainadd
            break
        fi
    done    
}
emailinput(){
    CKREG="^[a-z0-9!#\$%&'*+/=?^_\`{|}~-]+(\.[a-z0-9!#$%&'*+/=?^_\`{|}~-]+)*@([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?\$"
    EMAIL_DEFAULT="${WP_ADMIN_EMAIL}"
    if [ -z "${EMAIL_DEFAULT}" ] && wp_cli_installed; then
        EMAIL_DEFAULT=$(wp --path="${WPPATH}" --allow-root --skip-plugins --skip-themes option get admin_email 2>/dev/null)
    fi
    if [ -n "${EMAIL_DEFAULT}" ]; then
        printf "%s" "Certificate E-mail (press Enter to use WordPress admin email ${EMAIL_DEFAULT}): "
    else
        printf "%s" "Please enter your E-mail: "
    fi
    read EMAIL
    EMAIL="${EMAIL:-${EMAIL_DEFAULT}}"
    if [[ ${EMAIL} =~ ${CKREG} ]] ; then
      echo -e "The E-mail you entered is: \e[31m${EMAIL}\e[39m"
      printf "%s"  "Please verify it is correct: [y/N] "
    else
      echo -e "\nPlease enter a valid E-mail, exit setup\n"; exit 1
    fi  
}

rstlswscron(){
    echo '0 0 * * 3 root systemctl restart lsws' | sudo tee -a ${BOTCRON} > /dev/null
}

certbothook(){
    grep 'certbot.*restart lsws' ${BOTCRON} >/dev/null 2>&1
    if [ ${?} = 0 ]; then 
        echoG 'Web Server Restart hook already set!'
    else
        if [ "${OSNAME}" = 'ubuntu' ] || [ "${OSNAME}" = 'debian' ] ; then
            sed -i 's/0.*/&  --deploy-hook "systemctl restart lsws"/g' ${BOTCRON}
        elif [ "${OSNAME}" = 'centos' ]; then
            if [ "${OSVER}" = '7' ]; then
                echo "0 0,12 * * * root python -c 'import random; import time; time.sleep(random.random() * 3600)' && certbot renew -q --deploy-hook 'systemctl restart lsws'" \
                | sudo tee -a ${BOTCRON} > /dev/null
            elif [ "${OSVER}" = '8' ]; then
                echo "0 0,12 * * * root python3 -c 'import random; import time; time.sleep(random.random() * 3600)' && /usr/local/bin/certbot renew -q --deploy-hook 'systemctl restart lsws'" \
                | sudo tee -a ${BOTCRON} > /dev/null
            else
                echoY 'Please check certbot crontab'
            fi
        fi    
        rstlswscron
        grep 'restart lsws' ${BOTCRON} > /dev/null 2>&1
        if [ ${?} = 0 ]; then 
            echoG 'Certbot hook update success'
        else 
            echoY 'Please check certbot crond'
        fi
    fi       
}

lecertapply(){
    if [ ${TYPE} = 1 ]; then
        certbot certonly --non-interactive --agree-tos -m ${EMAIL} --webroot -w ${DOCHM} -d ${DOMAIN}
    elif [ ${TYPE} = 2 ]; then
        certbot certonly --non-interactive --agree-tos -m ${EMAIL} --webroot -w ${DOCHM} -d ${DOMAIN} -d ${WWW_DOMAIN}
    else
        echo 'Unknown type!'; exit 2    
    fi
    if [ ${?} -eq 0 ]; then
        echo "vhssl  {
            keyFile                 /etc/letsencrypt/live/${DOMAIN}/privkey.pem
            certFile                /etc/letsencrypt/live/${DOMAIN}/fullchain.pem
            certChain               1
        }" >> ${LSVHCFPATH}

        echoG "\ncertificate has been successfully installed..."
    else
        echo "Oops, something went wrong..."
        return 1
    fi
}

force_https() {
    if [ "${VHNAME}" != 'Example' ]; then 
        HTTPS_HTACCESS="${DOCHM}/.htaccess"
        if [ -d "${WPPATH}" ]; then
            HTTPS_HTACCESS="${WPPATH}/.htaccess"
        fi
        duplicateck "RewriteCond %{HTTPS} on" "${HTTPS_HTACCESS}"
        if [ ${?} = 1 ]; then 
            echo "$(echo '
### Forcing HTTPS rule start       
RewriteEngine On
RewriteCond %{HTTPS} off
RewriteRule (.*) https://%{HTTP_HOST}%{REQUEST_URI} [R=301,L]
### Forcing HTTPS rule end
            ' | cat - ${HTTPS_HTACCESS})" > ${HTTPS_HTACCESS}
        fi
    else 
        sed -i '/^  logLevel                0/a\ \ rules                   <<<END_rules \
RewriteCond %{SERVER_PORT} 80\nRewriteRule (.*) https://%{HTTP_HOST}%{REQUEST_URI} [R=301,L]\
\ \ END_rules' ${LSVHCFPATH}   
    fi    
    wp_update_url "https://${DOMAIN}"
    echoG "Force HTTPS rules has been added success."
}

endsetup(){
    sed -i '/domainsetup.sh/d' /etc/profile
}

aptupgradelist() {
    PACKAGE=$(cat ${UPDATELIST} | awk '{print $1}' | sed -n 2p)
    SECURITY=$(cat ${UPDATELIST} | awk '{print $1}' | sed -n 3p)
    if [ "${PACKAGE}" = '0' ] && [ "${SECURITY}" = '0' ]; then 
        UPDATE='FALSE'    
    fi    
}

yumupgradelist(){
    PACKAGE=$(yum check-update | grep -v '*\|Load*\|excluded' | wc -l)
    if [ "${PACKAGE}" = '0' ]; then 
        UPDATE='FALSE'
    fi    
}

aptgetupgrade() {
    apt-get update > /dev/null 2>&1
    echo -ne '#####                     (33%)\r'
    DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' upgrade > /dev/null 2>&1
    echo -ne '#############             (66%)\r'
    if [ -f /etc/apt/sources.list.d/mariadb_repo.list ]; then
        ### an apt bug
        mv  /etc/apt/sources.list.d/mariadb_repo.list /tmp/
    fi    
    #DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' dist-upgrade > /dev/null 2>&1
    echo -ne '####################      (99%)\r'
    apt-get clean > /dev/null 2>&1
    apt-get autoclean > /dev/null 2>&1
    systemctl daemon-reload > /dev/null 2>&1
    echo -ne '#######################   (100%)\r'
}

yumupgrade(){
    echo -ne '#                         (5%)\r'
    yum update -y > /dev/null 2>&1
    echo -ne '#######################   (100%)\r'
}
main_cert_setup(){
    CERT_ISSUED='FALSE'
    printf "%s"   "Do you wish to issue a Let's encrypt certificate for this domain? [y/N] "
    read TMP_YN
    if [[ "${TMP_YN}" =~ ^(y|Y) ]]; then
        domainverify
        while true; do 
            emailinput
            read TMP_YN
            if [[ "${TMP_YN}" =~ ^(y|Y) ]]; then
                if lecertapply; then
                    CERT_ISSUED='TRUE'
                    WP_ADMIN_EMAIL="${EMAIL}"
                else
                    echo "Certificate issuance failed. WordPress will use HTTP by default."
                fi
                break
            fi
        done   
        if [ "${CERT_ISSUED}" != 'TRUE' ]; then
            return 0
        fi
        certbothook 
        printf "%s"   "Do you wish to force HTTPS rewrite rule for this domain? [y/N] "
        read TMP_YN
        if [[ "${TMP_YN}" =~ ^(y|Y) ]]; then
            force_https
        fi
        restart_lsws
    fi        
}

main_upgrade(){
    if [ "${OSNAME}" = 'ubuntu' ]; then
        if [ ${PROVIDER} != 'aliyun' ]; then
            aptupgradelist
        fi    
    else
        yumupgradelist
    fi    
    #if [ "${UPDATE}" = 'TRUE' ]; then
        printf "%s"   "Do you wish to update the system now? This will update the web server as well. [Y/n]? "
        read TMP_YN
        if [[ ! "${TMP_YN}" =~ ^(n|N) ]]; then
            echoG "Update Starting..." 
            if [ "${OSNAME}" = 'ubuntu' ]; then 
                aptgetupgrade
            else
                yumupgrade
            fi    
            echoG "\nUpdate complete" 
        fi    
    #else
    #    echoG 'Your system is up to date'
    #fi
    if [ ! -d /usr/local/CyberCP ]; then
        echoG "\nEnjoy your accelarated OpenLiteSpeed server!\n"
    else
        echoG "\nEnjoy your accelarated CyberPanel server!\n"
    fi    
}

wp_cli_install(){
    if ! command -v wp >/dev/null 2>&1; then
        echo "WP-CLI is not installed. Please check the server and try again on your next SSH login."
        return 1
    fi
    while true; do
        echo
        echo "WordPress Setup"
        echo "---------------"
        if [ "${CERT_ISSUED}" = 'TRUE' ]; then
            WP_URL_DEFAULT="https://${DOMAIN:-${MY_IP}}"
        else
            WP_URL_DEFAULT="http://${DOMAIN:-${MY_IP}}"
        fi
        printf "%s" "WordPress site URL (press Enter to use ${WP_URL_DEFAULT}): "
        if ! read -r WP_URL; then
            echo
            return 1
        fi
        WP_URL="${WP_URL:-${WP_URL_DEFAULT}}"
        WP_URL="${WP_URL%/}"
        if [[ "${WP_URL}" != http://* && "${WP_URL}" != https://* ]]; then
            WP_URL="http://${WP_URL}"
        fi
        if [[ ! "${WP_URL}" =~ ^https?://[^/[:space:]]+$ ]]; then
            echo "Enter a domain or IP address without a path."
            continue
        fi
        WP_TITLE_DEFAULT="${DOMAIN:-My WordPress Site}"
        printf "%s" "Site Title (press Enter to use ${WP_TITLE_DEFAULT}): "
        if ! read -r WP_TITLE; then
            echo
            return 1
        fi
        WP_TITLE="${WP_TITLE:-${WP_TITLE_DEFAULT}}"
        printf "%s" "Admin Username (press Enter to use admin): "
        if ! read -r WP_ADMIN_USER; then
            echo
            return 1
        fi
        WP_ADMIN_USER="${WP_ADMIN_USER:-admin}"
        printf "%s" "Admin Password (leave blank to generate a random password): "
        if ! IFS= read -r -s WP_ADMIN_PASSWORD; then
            echo
            return 1
        fi
        echo
        WP_ADMIN_PASSWORD_GENERATED='FALSE'
        if [ -z "${WP_ADMIN_PASSWORD}" ]; then
            if ! command -v openssl >/dev/null 2>&1; then
                echo "OpenSSL is required to generate a secure admin password. Please install OpenSSL or enter a password."
                return 1
            fi
            WP_ADMIN_PASSWORD=$(openssl rand -hex 16) || return 1
            WP_ADMIN_PASSWORD_GENERATED='TRUE'
        else
            printf "%s" "Confirm Admin Password: "
            if ! IFS= read -r -s WP_ADMIN_PASSWORD_CONFIRM; then
                echo
                return 1
            fi
            echo
            if [ "${WP_ADMIN_PASSWORD}" != "${WP_ADMIN_PASSWORD_CONFIRM}" ]; then
                echo "The passwords do not match."
                continue
            fi
        fi
        if [ -n "${WP_ADMIN_EMAIL}" ]; then
            printf "%s" "Admin Email (press Enter to use ${WP_ADMIN_EMAIL}): "
        else
            printf "%s" "Admin Email: "
        fi
        if ! read -r WP_ADMIN_EMAIL_INPUT; then
            echo
            return 1
        fi
        WP_ADMIN_EMAIL="${WP_ADMIN_EMAIL_INPUT:-${WP_ADMIN_EMAIL}}"
        if [ -z "${WP_ADMIN_EMAIL}" ]; then
            echo "An admin email is required."
            return 1
        fi
        echo
        echo "Review your WordPress setup"
        echo "URL: ${WP_URL}"
        echo "Site Title: ${WP_TITLE}"
        echo "Admin Username: ${WP_ADMIN_USER}"
        echo "Admin Email: ${WP_ADMIN_EMAIL}"
        printf "%s" "Continue with these settings? [Y/n] "
        if ! read -r TMP_YN; then
            echo
            return 1
        fi
        if [[ "${TMP_YN}" =~ ^(n|N) ]]; then
            continue
        fi
        if ! wp --path="${WPPATH}" --allow-root core install \
            --url="${WP_URL}" \
            --title="${WP_TITLE}" \
            --admin_user="${WP_ADMIN_USER}" \
            --admin_password="${WP_ADMIN_PASSWORD}" \
            --admin_email="${WP_ADMIN_EMAIL}" \
            --skip-email; then
            echo "WordPress installation did not complete. No completion state was saved. Please try again on your next SSH login."
            return 1
        fi
        if [ "${WP_ADMIN_PASSWORD_GENERATED}" = 'TRUE' ]; then
            echo "Generated admin password (save it now): ${WP_ADMIN_PASSWORD}"
        fi
        if ! wp_cli_installed; then
            echo "WordPress installation could not be verified. Please try again on your next SSH login."
            return 1
        fi
        unset WP_ADMIN_PASSWORD WP_ADMIN_PASSWORD_CONFIRM
        return 0
    done
}

main(){
    check_os
    providerck
    get_ip
    if [ -f "${PENDING_SETUP_FILE}" ]; then
        load_pending_wp_install || return 1
    fi
    if wp_cli_installed; then
        rm -f "${PENDING_SETUP_FILE}"
        activate_wordpress_docroot || return 1
        if [ ! -d /usr/local/CyberCP ]; then
            main_domain_setup
            if [ "${DOMAIN_SETUP_SKIPPED}" = 'TRUE' ]; then
                echo "WordPress is already installed. Domain setup will be available again on your next login."
                return 0
            fi
            main_cert_setup
        fi
        main_upgrade
        endsetup
        gcp_sudo
        REMOVE_SCRIPT='TRUE'
        return 0
    fi   
    if { [ "${WP_INSTALL_DEFERRED}" != 'TRUE' ] || [ "${DOMAIN_SETUP_SKIPPED}" = 'TRUE' ]; } && [ ! -d /usr/local/CyberCP ]; then
        main_domain_setup
        if [ "${DOMAIN_SETUP_SKIPPED}" != 'TRUE' ]; then
            main_cert_setup
        fi
    fi
    printf "%s" "Would you like to complete the WordPress installation now? [Y/n] "
    if ! read -r TMP_YN; then
        echo
        return 1
    fi
    if [[ "${TMP_YN}" =~ ^(n|N) ]]; then
        if ! save_pending_wp_install; then
            echo "Could not save the pending WordPress installation. The setup prompt may not return on your next login."
            return 1
        fi
        echo "WordPress installation deferred. This prompt will return on your next login."
        main_upgrade
        return 0
    fi
    wp_cli_install || return 1
    activate_wordpress_docroot || return 1
    rm -f "${PENDING_SETUP_FILE}"
    echoG "WordPress installation completed."
    if [ "${DOMAIN_SETUP_SKIPPED}" = 'TRUE' ]; then
        echo "Domain setup will be available on your next login."
        main_upgrade
        gcp_sudo
        return 0
    fi
    main_upgrade
    endsetup
    gcp_sudo
    REMOVE_SCRIPT='TRUE'
}
main
if [ "${REMOVE_SCRIPT}" = 'TRUE' ]; then
    rm -- "$0"
fi
exit 0
