FROM ubuntu:24.04
RUN apt-get update && apt-get install -y apache2 libapache2-mod-fcgid \
    && rm -rf /var/lib/apt/lists/* && a2enmod fcgid rewrite
COPY apache.conf /etc/apache2/sites-available/000-default.conf
CMD ["apache2ctl", "-D", "FOREGROUND"]
