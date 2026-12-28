#!/bin/sh
php /var/www/html/occ app:enable deck
php /var/www/html/occ app:disable firstrunwizard # its welcome covers the board at every visit
