// 多语言翻译表：key = tr() 的英文原文（运行时值），value = {lang: 译文}。
// 覆盖 ru / es / fr / fa；查不到回落英文。含 $var 的 key 按模板匹配并回填插值。
// 新增语言：往每条目里加一个 lang 码即可，调用点不用动。
const Map<String, Map<String, String>> kL10n = {
  ' · expires \$date': {
    'ru': ' · истекает \$date', 'es': ' · vence \$date',
    'fr': ' · expire le \$date', 'fa': ' · انقضا \$date'},
  ' · no auto-renewal': {
    'ru': ' · без автопродления', 'es': ' · sin renovación automática',
    'fr': ' · sans renouvellement auto', 'fa': ' · بدون تمدید خودکار'},
  '\$_bonusDays d': {
    'ru': '\$_bonusDays д', 'es': '\$_bonusDays d',
    'fr': '\$_bonusDays j', 'fa': '\$_bonusDays روز'},
  '\$_inviteCount': {
    'ru': '\$_inviteCount', 'es': '\$_inviteCount',
    'fr': '\$_inviteCount', 'fa': '\$_inviteCount'},
  '\${_fmt(remainingSec)} left': {
    'ru': 'осталось \${_fmt(remainingSec)}', 'es': 'quedan \${_fmt(remainingSec)}',
    'fr': 'reste \${_fmt(remainingSec)}', 'fa': '\${_fmt(remainingSec)} باقی'},
  '(\$days d left)': {
    'ru': '(осталось \$days д)', 'es': '(quedan \$days d)',
    'fr': '(reste \$days j)', 'fa': '(\$days روز باقی)'},
  '+\$kAdRewardMinutes min': {
    'ru': '+\$kAdRewardMinutes мин', 'es': '+\$kAdRewardMinutes min',
    'fr': '+\$kAdRewardMinutes min', 'fa': '+\$kAdRewardMinutes دقیقه'},
  '8 devices': {
    'ru': '8 устройств', 'es': '8 dispositivos',
    'fr': '8 appareils', 'fa': '۸ دستگاه'},
  'Acceleration': {
    'ru': 'Ускорение', 'es': 'Aceleración',
    'fr': 'Accélération', 'fa': 'شتاب'},
  'Acceleration & security · reconnect to apply': {
    'ru': 'Ускорение и защита · переподключитесь', 'es': 'Aceleración y seguridad · reconecta para aplicar',
    'fr': 'Accélération & sécurité · reconnectez pour appliquer', 'fa': 'شتاب و امنیت · برای اعمال دوباره وصل شوید'},
  'Acceleration protocol': {
    'ru': 'Протокол ускорения', 'es': 'Protocolo de aceleración',
    'fr': 'Protocole d\'accélération', 'fa': 'پروتکل شتاب'},
  'Account deleted.': {
    'ru': 'Аккаунт удалён.', 'es': 'Cuenta eliminada.',
    'fr': 'Compte supprimé.', 'fa': 'حساب حذف شد.'},
  'Account deleted. Remember to cancel auto-renewal in Settings → Apple Account → Subscriptions.': {
    'ru': 'Аккаунт удалён. Не забудьте отменить автопродление: Настройки → Apple ID → Подписки.',
    'es': 'Cuenta eliminada. Recuerda cancelar la renovación automática en Ajustes → Cuenta Apple → Suscripciones.',
    'fr': 'Compte supprimé. Pensez à annuler le renouvellement auto dans Réglages → Compte Apple → Abonnements.',
    'fa': 'حساب حذف شد. یادتان باشد تمدید خودکار را در Settings → Apple Account → Subscriptions لغو کنید.'},
  'Ad not ready. Make sure you\'re connected (ads download in the background), then retry — or go Premium.': {
    'ru': 'Реклама не готова. Убедитесь, что вы подключены (реклама загружается в фоне), затем повторите — или оформите Premium.',
    'es': 'Anuncio no disponible. Asegúrate de estar conectado (los anuncios se descargan en segundo plano) e inténtalo de nuevo — o pásate a Premium.',
    'fr': 'Pub non prête. Vérifiez que vous êtes connecté (les pubs se téléchargent en arrière-plan), puis réessayez — ou passez Premium.',
    'fa': 'تبلیغ آماده نیست. مطمئن شوید متصل هستید (تبلیغ‌ها در پس‌زمینه دانلود می‌شوند) سپس دوباره تلاش کنید — یا Premium بگیرید.'},
  'Added': {
    'ru': 'Добавлено', 'es': 'Añadido',
    'fr': 'Ajouté', 'fa': 'اضافه شد'},
  'Ads': {
    'ru': 'Реклама', 'es': 'Anuncios',
    'fr': 'Pubs', 'fa': 'تبلیغات'},
  'Alipay': {
    'ru': 'Alipay', 'es': 'Alipay', 'fr': 'Alipay', 'fa': 'Alipay'},
  'All': {
    'ru': 'Все', 'es': 'Todos', 'fr': 'Tous', 'fa': 'همه'},
  'All nodes': {
    'ru': 'Все узлы', 'es': 'Todos los nodos',
    'fr': 'Tous les nœuds', 'fa': 'همه گره‌ها'},
  'All via node': {
    'ru': 'Весь через узел', 'es': 'Todo por el nodo',
    'fr': 'Tout via le nœud', 'fa': 'همه از گره'},
  'Already subscribed — refresh': {
    'ru': 'Уже подписаны — обновить', 'es': 'Ya suscrito — actualizar',
    'fr': 'Déjà abonné — actualiser', 'fa': 'قبلاً مشترک شده‌اید — تازه‌سازی'},
  'Appearance': {
    'ru': 'Оформление', 'es': 'Apariencia',
    'fr': 'Apparence', 'fa': 'ظاهر'},
  'Apply': {
    'ru': 'Применить', 'es': 'Aplicar',
    'fr': 'Appliquer', 'fa': 'اعمال'},
  'Auto': {
    'ru': 'Авто', 'es': 'Auto', 'fr': 'Auto', 'fa': 'خودکار'},
  'Auto by network': {
    'ru': 'Авто по сети', 'es': 'Auto según la red',
    'fr': 'Auto selon le réseau', 'fa': 'خودکار بر اساس شبکه'},
  'Auto select': {
    'ru': 'Автовыбор', 'es': 'Selección automática',
    'fr': 'Sélection auto', 'fa': 'انتخاب خودکار'},
  'Auto · fastest, least-busy node': {
    'ru': 'Авто · самый быстрый и свободный узел', 'es': 'Auto · nodo más rápido y menos ocupado',
    'fr': 'Auto · nœud le plus rapide et libre', 'fa': 'خودکار · سریع‌ترین و خلوت‌ترین گره'},
  'Auto · pick a working free node': {
    'ru': 'Авто · рабочий бесплатный узел', 'es': 'Auto · elige un nodo gratuito que funcione',
    'fr': 'Auto · choisit un nœud gratuit qui marche', 'fa': 'خودکار · یک گره رایگان سالم'},
  'BEST': {
    'ru': 'ВЫГОДНО', 'es': 'MEJOR', 'fr': 'TOP', 'fa': 'بهترین'},
  'Best': {
    'ru': 'Лучший', 'es': 'Mejor', 'fr': 'Top', 'fa': 'پیشنهاد'},
  'Billed via App Store / Google Play': {
    'ru': 'Оплата через App Store / Google Play', 'es': 'Facturado vía App Store / Google Play',
    'fr': 'Facturé via App Store / Google Play', 'fa': 'پرداخت از App Store / Google Play'},
  'Bonus': {
    'ru': 'Бонус', 'es': 'Bono', 'fr': 'Bonus', 'fa': 'جایزه'},
  'Browser opened — finish Google sign-in there and you will return automatically': {
    'ru': 'Браузер открыт — завершите вход Google там, и вы вернётесь автоматически',
    'es': 'Se abrió el navegador — termina ahí el inicio de Google y volverás automáticamente',
    'fr': 'Navigateur ouvert — terminez la connexion Google là-bas et vous reviendrez automatiquement',
    'fa': 'مرورگر باز شد — ورود گوگل را آنجا تمام کنید و خودکار برمی‌گردید'},
  'Busy': {
    'ru': 'Занято', 'es': 'Ocupado', 'fr': 'Occupé', 'fa': 'شلوغ'},
  'By subscribing you agree to the ': {
    'ru': 'Оформляя подписку, вы соглашаетесь с ', 'es': 'Al suscribirte aceptas los ',
    'fr': 'En vous abonnant, vous acceptez les ', 'fa': 'با اشتراک شما می‌پذیرید: '},
  'CN direct + anti-pollution': {
    'ru': 'Прямой CN + анти-загрязнение', 'es': 'CN directo + anti-polución',
    'fr': 'CN direct + anti-pollution', 'fa': 'مستقیم CN + ضد آلودگی'},
  'Cancel': {
    'ru': 'Отмена', 'es': 'Cancelar', 'fr': 'Annuler', 'fa': 'لغو'},
  'Change email': {
    'ru': 'Сменить email', 'es': 'Cambiar email',
    'fr': 'Changer d\'email', 'fa': 'تغییر ایمیل'},
  'Check the email sent to \${_emailCtrl.text}\\nand enter the 6-digit code': {
    'ru': 'Проверьте письмо на \${_emailCtrl.text}\\nи введите 6-значный код',
    'es': 'Revisa el correo enviado a \${_emailCtrl.text}\\ne introduce el código de 6 dígitos',
    'fr': 'Vérifiez l\'email envoyé à \${_emailCtrl.text}\\net entrez le code à 6 chiffres',
    'fa': 'ایمیل ارسال‌شده به \${_emailCtrl.text}\\nرا ببینید و کد ۶ رقمی را وارد کنید'},
  'China': {
    'ru': 'Китай', 'es': 'China', 'fr': 'Chine', 'fa': 'چین'},
  'Close': {
    'ru': 'Закрыть', 'es': 'Cerrar', 'fr': 'Fermer', 'fa': 'بستن'},
  'Cloudflare relay': {
    'ru': 'Ретранслятор Cloudflare', 'es': 'Relay Cloudflare',
    'fr': 'Relais Cloudflare', 'fa': 'رله Cloudflare'},
  'Code': {
    'ru': 'Код', 'es': 'Código', 'fr': 'Code', 'fa': 'کد'},
  'Code copied': {
    'ru': 'Код скопирован', 'es': 'Código copiado',
    'fr': 'Code copié', 'fa': 'کد کپی شد'},
  'Code sent': {
    'ru': 'Код отправлен', 'es': 'Código enviado',
    'fr': 'Code envoyé', 'fa': 'کد ارسال شد'},
  'Config / Login': {
    'ru': 'Настройка / Вход', 'es': 'Configuración / Acceso',
    'fr': 'Config / Connexion', 'fa': 'پیکربندی / ورود'},
  'Connect': {
    'ru': 'Подключить', 'es': 'Conectar', 'fr': 'Connecter', 'fa': 'اتصال'},
  'Connected': {
    'ru': 'Подключено', 'es': 'Conectado', 'fr': 'Connecté', 'fa': 'متصل'},
  'Connected but no internet': {
    'ru': 'Подключено, но нет интернета', 'es': 'Conectado pero sin internet',
    'fr': 'Connecté mais pas d\'internet', 'fa': 'متصل اما اینترنت نیست'},
  'Connected: changes to the per-app list take effect only after you disconnect and reconnect.': {
    'ru': 'Подключено: изменения списка приложений вступят в силу после переподключения.',
    'es': 'Conectado: los cambios en la lista por app se aplican al desconectar y reconectar.',
    'fr': 'Connecté : les changements de la liste par app s\'appliquent après déconnexion/reconnexion.',
    'fa': 'متصل: تغییرات فهرست برنامه‌ها فقط بعد از قطع و وصل مجدد اعمال می‌شود.'},
  'Connecting': {
    'ru': 'Подключение', 'es': 'Conectando', 'fr': 'Connexion', 'fa': 'در حال اتصال'},
  'Connecting…': {
    'ru': 'Подключение…', 'es': 'Conectando…', 'fr': 'Connexion…', 'fa': 'در حال اتصال…'},
  'Connection': {
    'ru': 'Подключение', 'es': 'Conexión', 'fr': 'Connexion', 'fa': 'اتصال'},
  'Connection failed, try another node': {
    'ru': 'Не удалось подключиться, попробуйте другой узел', 'es': 'Falló la conexión, prueba otro nodo',
    'fr': 'Échec de connexion, essayez un autre nœud', 'fa': 'اتصال ناموفق بود، گره دیگری را امتحان کنید'},
  'Connection mode': {
    'ru': 'Режим подключения', 'es': 'Modo de conexión',
    'fr': 'Mode de connexion', 'fa': 'حالت اتصال'},
  'Connection multiplexing': {
    'ru': 'Мультиплексирование соединений', 'es': 'Multiplexación de conexiones',
    'fr': 'Multiplexage des connexions', 'fa': 'مالتی‌پلکس اتصال‌ها'},
  'Contact support': {
    'ru': 'Связаться с поддержкой', 'es': 'Contactar soporte',
    'fr': 'Contacter le support', 'fa': 'تماس با پشتیبانی'},
  'Copy code': {
    'ru': 'Скопировать код', 'es': 'Copiar código',
    'fr': 'Copier le code', 'fa': 'کپی کد'},
  'Current node': {
    'ru': 'Текущий узел', 'es': 'Nodo actual',
    'fr': 'Nœud actuel', 'fa': 'گره فعلی'},
  'DNS leak protection': {
    'ru': 'Защита от утечек DNS', 'es': 'Protección contra fugas DNS',
    'fr': 'Protection anti-fuite DNS', 'fa': 'محافظت از نشت DNS'},
  'DNS scheme': {
    'ru': 'Схема DNS', 'es': 'Esquema DNS', 'fr': 'Schéma DNS', 'fa': 'طرح DNS'},
  'Dark': {
    'ru': 'Тёмная', 'es': 'Oscuro', 'fr': 'Sombre', 'fa': 'تیره'},
  'Delete account': {
    'ru': 'Удалить аккаунт', 'es': 'Eliminar cuenta',
    'fr': 'Supprimer le compte', 'fa': 'حذف حساب'},
  'Delete permanently': {
    'ru': 'Удалить навсегда', 'es': 'Eliminar permanentemente',
    'fr': 'Supprimer définitivement', 'fa': 'حذف دائمی'},
  'Devices': {
    'ru': 'Устройства', 'es': 'Dispositivos', 'fr': 'Appareils', 'fa': 'دستگاه‌ها'},
  'Direct UDP, fastest': {
    'ru': 'Прямой UDP, самый быстрый', 'es': 'UDP directo, el más rápido',
    'fr': 'UDP direct, le plus rapide', 'fa': 'UDP مستقیم، سریع‌ترین'},
  'Direct first, auto-fallback': {
    'ru': 'Сначала напрямую, авто-переключение', 'es': 'Directo primero, cambio automático',
    'fr': 'Direct d\'abord, bascule auto', 'fa': 'اول مستقیم، جایگزین خودکار'},
  'Direct list': {
    'ru': 'Прямой список', 'es': 'Lista directa',
    'fr': 'Liste directe', 'fa': 'فهرست مستقیم'},
  'Disconnect first to switch mode': {
    'ru': 'Сначала отключитесь, чтобы сменить режим', 'es': 'Desconecta primero para cambiar de modo',
    'fr': 'Déconnectez-vous d\'abord pour changer de mode', 'fa': 'برای تغییر حالت اول قطع شوید'},
  'Disconnecting…': {
    'ru': 'Отключение…', 'es': 'Desconectando…',
    'fr': 'Déconnexion…', 'fa': 'در حال قطع…'},
  'Down': {
    'ru': 'Загрузка', 'es': 'Bajada', 'fr': 'Descendant', 'fa': 'دانلود'},
  'Dynamic': {
    'ru': 'Динамический', 'es': 'Dinámico', 'fr': 'Dynamique', 'fa': 'پویا'},
  'Earned': {
    'ru': 'Заработано', 'es': 'Ganado', 'fr': 'Gagné', 'fa': 'کسب‌شده'},
  'Email': {
    'ru': 'Email', 'es': 'Email', 'fr': 'Email', 'fa': 'ایمیل'},
  'Email code sign-in. Free users get daily time.': {
    'ru': 'Вход по коду из email. Бесплатным пользователям — ежедневное время.',
    'es': 'Acceso por código de email. Los usuarios gratis tienen tiempo diario.',
    'fr': 'Connexion par code email. Les utilisateurs gratuits ont du temps chaque jour.',
    'fa': 'ورود با کد ایمیلی. کاربران رایگان هر روز زمان رایگان دارند.'},
  'Enabled': {
    'ru': 'Включено', 'es': 'Activado', 'fr': 'Activé', 'fa': 'فعال'},
  'Encrypt resolver queries with DoH (reconnect to apply)': {
    'ru': 'Шифровать DNS-запросы через DoH (переподключитесь)',
    'es': 'Cifrar consultas DNS con DoH (reconecta para aplicar)',
    'fr': 'Chiffrer les requêtes DNS via DoH (reconnectez pour appliquer)',
    'fa': 'رمزنگاری درخواست‌های DNS با DoH (برای اعمال دوباره وصل شوید)'},
  'Encryption': {
    'ru': 'Шифрование', 'es': 'Cifrado', 'fr': 'Chiffrement', 'fa': 'رمزنگاری'},
  'Enter a referral code': {
    'ru': 'Введите реферальный код', 'es': 'Introduce un código de referido',
    'fr': 'Entrez un code de parrainage', 'fa': 'کد معرفی را وارد کنید'},
  'Enter referral code': {
    'ru': 'Введите код приглашения', 'es': 'Introduce el código de invitación',
    'fr': 'Entrez le code d\'invitation', 'fa': 'کد دعوت را وارد کنید'},
  'Enter the 6-digit code': {
    'ru': 'Введите 6-значный код', 'es': 'Introduce el código de 6 dígitos',
    'fr': 'Entrez le code à 6 chiffres', 'fa': 'کد ۶ رقمی را وارد کنید'},
  'Enter your email': {
    'ru': 'Введите ваш email', 'es': 'Introduce tu email',
    'fr': 'Entrez votre email', 'fa': 'ایمیل خود را وارد کنید'},
  'Error': {
    'ru': 'Ошибка', 'es': 'Error', 'fr': 'Erreur', 'fa': 'خطا'},
  'Error info': {
    'ru': 'Информация об ошибке', 'es': 'Info del error',
    'fr': 'Info erreur', 'fa': 'اطلاعات خطا'},
  'Error info ●': {
    'ru': 'Информация об ошибке ●', 'es': 'Info del error ●',
    'fr': 'Info erreur ●', 'fa': 'اطلاعات خطا ●'},
  'Exit': {
    'ru': 'Выход', 'es': 'Salir', 'fr': 'Quitter', 'fa': 'خروج'},
  'Exit app': {
    'ru': 'Выйти из приложения', 'es': 'Salir de la app',
    'fr': 'Quitter l\'app', 'fa': 'خروج از برنامه'},
  'Expires': {
    'ru': 'Истекает', 'es': 'Vence', 'fr': 'Expire', 'fa': 'انقضا'},
  'Failed to load': {
    'ru': 'Не удалось загрузить', 'es': 'Error al cargar',
    'fr': 'Échec du chargement', 'fa': 'بارگیری ناموفق'},
  'Fake-IP': {
    'ru': 'Fake-IP', 'es': 'Fake-IP', 'fr': 'Fake-IP', 'fa': 'Fake-IP'},
  'Fast · Secure · Worldwide': {
    'ru': 'Быстро · Надёжно · По всему миру', 'es': 'Rápido · Seguro · Mundial',
    'fr': 'Rapide · Sûr · Mondial', 'fa': 'سریع · امن · جهانی'},
  'Fast, secure, worldwide': {
    'ru': 'Быстро, надёжно, по всему миру', 'es': 'Rápido, seguro, mundial',
    'fr': 'Rapide, sûr, mondial', 'fa': 'سریع، امن، جهانی'},
  'Fixed-rate congestion control (Brutal)': {
    'ru': 'Фиксированная скорость (Brutal)', 'es': 'Control de congestión fijo (Brutal)',
    'fr': 'Contrôle de congestion fixe (Brutal)', 'fa': 'کنترل ازدحام نرخ ثابت (Brutal)'},
  'Free': {
    'ru': 'Бесплатно', 'es': 'Gratis', 'fr': 'Gratuit', 'fa': 'رایگان'},
  'Free source': {
    'ru': 'Бесплатный источник', 'es': 'Fuente gratuita',
    'fr': 'Source gratuite', 'fa': 'منبع رایگان'},
  'Free time used up — watch an ad or upgrade to connect': {
    'ru': 'Бесплатное время вышло — посмотрите рекламу или перейдите на Premium',
    'es': 'Tiempo gratis agotado — mira un anuncio o mejora para conectar',
    'fr': 'Temps gratuit épuisé — regardez une pub ou passez Premium',
    'fa': 'زمان رایگان تمام شد — تبلیغ ببینید یا ارتقا دهید تا وصل شوید'},
  'Free users get daily connection time that resets each day. Watch ads or go premium for more.': {
    'ru': 'Бесплатные пользователи получают ежедневное время подключения. Смотрите рекламу или оформите Premium.',
    'es': 'Los usuarios gratis tienen tiempo de conexión diario que se reinicia cada día. Mira anuncios o pásate a Premium.',
    'fr': 'Les utilisateurs gratuits ont du temps de connexion quotidien réinitialisé chaque jour. Regardez des pubs ou passez Premium.',
    'fa': 'کاربران رایگان هر روز زمان اتصال رایگان دارند که روزانه بازنشانی می‌شود. برای بیشتر تبلیغ ببینید یا Premium بگیرید.'},
  'Full': {
    'ru': 'Полный', 'es': 'Completo', 'fr': 'Complet', 'fa': 'کامل'},
  'General': {
    'ru': 'Общие', 'es': 'General', 'fr': 'Général', 'fa': 'عمومی'},
  'Global': {
    'ru': 'Глобальный', 'es': 'Global', 'fr': 'Global', 'fa': 'سراسری'},
  'Global mode is on: the per-app list is ignored and all traffic goes through the VPN. Switch to Smart mode for the list to take effect.': {
    'ru': 'Включён глобальный режим: список приложений игнорируется, весь трафик идёт через VPN. Переключитесь на Smart, чтобы список работал.',
    'es': 'Modo global activado: la lista por app se ignora y todo el tráfico pasa por la VPN. Cambia a modo Smart para que la lista se aplique.',
    'fr': 'Mode global actif : la liste par app est ignorée et tout le trafic passe par le VPN. Passez en mode Smart pour appliquer la liste.',
    'fa': 'حالت سراسری فعال است: فهرست برنامه‌ها نادیده گرفته می‌شود و همه ترافیک از VPN می‌گذرد. برای اعمال فهرست به حالت Smart بروید.'},
  'Go Premium': {
    'ru': 'Перейти на Premium', 'es': 'Hazte Premium',
    'fr': 'Passer Premium', 'fa': 'Premium بگیرید'},
  'Handshaking…': {
    'ru': 'Рукопожатие…', 'es': 'Negociando…',
    'fr': 'Négociation…', 'fa': 'در حال دست‌دادن…'},
  'Have an account? Sign in': {
    'ru': 'Есть аккаунт? Войти', 'es': '¿Tienes cuenta? Inicia sesión',
    'fr': 'Un compte ? Connectez-vous', 'fa': 'حساب دارید؟ وارد شوید'},
  'Help': {
    'ru': 'Помощь', 'es': 'Ayuda', 'fr': 'Aide', 'fa': 'راهنما'},
  'Help & FAQ': {
    'ru': 'Помощь и FAQ', 'es': 'Ayuda y FAQ',
    'fr': 'Aide & FAQ', 'fa': 'راهنما و سوالات'},
  'Home': {
    'ru': 'Главная', 'es': 'Inicio', 'fr': 'Accueil', 'fa': 'خانه'},
  'How do I choose a node?': {
    'ru': 'Как выбрать узел?', 'es': '¿Cómo elijo un nodo?',
    'fr': 'Comment choisir un nœud ?', 'fa': 'گره را چطور انتخاب کنم؟'},
  'How do I connect?': {
    'ru': 'Как подключиться?', 'es': '¿Cómo conecto?',
    'fr': 'Comment se connecter ?', 'fa': 'چطور وصل شوم؟'},
  'How to extend with ads?': {
    'ru': 'Как продлить время рекламой?', 'es': '¿Cómo ganar tiempo con anuncios?',
    'fr': 'Comment gagner du temps avec les pubs ?', 'fa': 'چطور با تبلیغ زمان بگیرم؟'},
  'Idle': {
    'ru': 'Свободен', 'es': 'Libre', 'fr': 'Fluide', 'fa': 'خلوت'},
  'If you subscribed via the App Store, cancel the auto-renewal separately ': {
    'ru': 'Если вы подписались через App Store, отмените автопродление отдельно ',
    'es': 'Si te suscribiste por App Store, cancela la renovación automática por separado ',
    'fr': 'Si vous vous êtes abonné via l\'App Store, annulez le renouvellement auto séparément ',
    'fa': 'اگر از App Store اشتراک گرفته‌اید، تمدید خودکار را جداگانه لغو کنید '},
  'In-App': {
    'ru': 'В приложении', 'es': 'En la app', 'fr': 'Dans l\'app', 'fa': 'درون‌برنامه‌ای'},
  'In-App Purchase': {
    'ru': 'Покупка в приложении', 'es': 'Compra en la app',
    'fr': 'Achat intégré', 'fa': 'خرید درون‌برنامه‌ای'},
  'In-app purchase coming soon 🎉': {
    'ru': 'Покупки в приложении скоро 🎉', 'es': 'Compras en la app próximamente 🎉',
    'fr': 'Achats intégrés bientôt 🎉', 'fa': 'خرید درون‌برنامه‌ای به‌زودی 🎉'},
  'Invalid or expired code, please try again': {
    'ru': 'Код неверный или истёк, попробуйте снова', 'es': 'Código inválido o caducado, inténtalo de nuevo',
    'fr': 'Code invalide ou expiré, réessayez', 'fa': 'کد نامعتبر یا منقضی است، دوباره تلاش کنید'},
  'Invite friends': {
    'ru': 'Пригласить друзей', 'es': 'Invitar amigos',
    'fr': 'Inviter des amis', 'fa': 'دعوت از دوستان'},
  'Invited': {
    'ru': 'Приглашено', 'es': 'Invitados', 'fr': 'Invités', 'fa': 'دعوت‌شده'},
  'Kill switch': {
    'ru': 'Аварийный выключатель', 'es': 'Kill switch',
    'fr': 'Kill switch', 'fa': 'قطع اضطراری'},
  'Language': {
    'ru': 'Язык', 'es': 'Idioma', 'fr': 'Langue', 'fa': 'زبان'},
  'Last 7 days': {
    'ru': 'Последние 7 дней', 'es': 'Últimos 7 días',
    'fr': '7 derniers jours', 'fa': '۷ روز گذشته'},
  'Later': {
    'ru': 'Позже', 'es': 'Más tarde', 'fr': 'Plus tard', 'fa': 'بعداً'},
  'Light': {
    'ru': 'Средне', 'es': 'Medio', 'fr': 'Moyen', 'fa': 'متوسط'},
  'Loading ad, please wait…': {
    'ru': 'Загрузка рекламы, подождите…', 'es': 'Cargando anuncio, espera…',
    'fr': 'Chargement de la pub, patientez…', 'fa': 'در حال بارگیری تبلیغ…'},
  'Loss-resistant boost': {
    'ru': 'Устойчивость к потерям', 'es': 'Refuerzo anti-pérdida',
    'fr': 'Boost anti-perte', 'fa': 'تقویت ضد افت'},
  'Manage subscription': {
    'ru': 'Управление подпиской', 'es': 'Gestionar suscripción',
    'fr': 'Gérer l\'abonnement', 'fa': 'مدیریت اشتراک'},
  'Me': {
    'ru': 'Профиль', 'es': 'Yo', 'fr': 'Moi', 'fa': 'من'},
  'Membership Terms': {
    'ru': 'Условия подписки', 'es': 'Términos de suscripción',
    'fr': 'Conditions d\'abonnement', 'fa': 'شرایط عضویت'},
  'Membership restored 🎉': {
    'ru': 'Подписка восстановлена 🎉', 'es': 'Suscripción restaurada 🎉',
    'fr': 'Abonnement restauré 🎉', 'fa': 'اشتراک بازیابی شد 🎉'},
  'MirrorSpeed invite': {
    'ru': 'Приглашение MirrorSpeed', 'es': 'Invitación de MirrorSpeed',
    'fr': 'Invitation MirrorSpeed', 'fa': 'دعوت MirrorSpeed'},
  'Moderate': {
    'ru': 'Умеренно', 'es': 'Moderado', 'fr': 'Modéré', 'fa': 'متعادل'},
  'More': {
    'ru': 'Ещё', 'es': 'Más', 'fr': 'Plus', 'fa': 'بیشتر'},
  'Multiplex streams over fewer connections': {
    'ru': 'Мультиплекс потоков по меньшему числу соединений',
    'es': 'Multiplexar flujos en menos conexiones',
    'fr': 'Multiplexer les flux sur moins de connexions',
    'fa': 'مالتی‌پلکس جریان‌ها روی اتصال‌های کمتر'},
  'Multiplex streams over fewer connections (smux)': {
    'ru': 'Мультиплекс потоков по меньшему числу соединений (smux)',
    'es': 'Multiplexar flujos en menos conexiones (smux)',
    'fr': 'Multiplexer les flux sur moins de connexions (smux)',
    'fa': 'مالتی‌پلکس جریان‌ها روی اتصال‌های کمتر (smux)'},
  'Network': {
    'ru': 'Сеть', 'es': 'Red', 'fr': 'Réseau', 'fa': 'شبکه'},
  'New version v\$version — tap to update': {
    'ru': 'Новая версия v\$version — нажмите, чтобы обновить',
    'es': 'Nueva versión v\$version — toca para actualizar',
    'fr': 'Nouvelle version v\$version — touchez pour mettre à jour',
    'fa': 'نسخه جدید v\$version — برای به‌روزرسانی بزنید'},
  'No account? Sign up': {
    'ru': 'Нет аккаунта? Регистрация', 'es': '¿Sin cuenta? Regístrate',
    'fr': 'Pas de compte ? Inscrivez-vous', 'fa': 'حساب ندارید؟ ثبت‌نام'},
  'No active subscription': {
    'ru': 'Нет активной подписки', 'es': 'Sin suscripción activa',
    'fr': 'Aucun abonnement actif', 'fa': 'اشتراک فعال نیست'},
  'No ads': {
    'ru': 'Без рекламы', 'es': 'Sin anuncios', 'fr': 'Sans pubs', 'fa': 'بدون تبلیغ'},
  'No errors ✅': {
    'ru': 'Нет ошибок ✅', 'es': 'Sin errores ✅',
    'fr': 'Aucune erreur ✅', 'fa': 'بدون خطا ✅'},
  'No nodes available': {
    'ru': 'Нет доступных узлов', 'es': 'No hay nodos disponibles',
    'fr': 'Aucun nœud disponible', 'fa': 'گره‌ای موجود نیست'},
  'No shared nodes — tap refresh': {
    'ru': 'Нет общих узлов — нажмите обновить', 'es': 'Sin nodos compartidos — toca actualizar',
    'fr': 'Aucun nœud partagé — touchez actualiser', 'fa': 'گره مشترکی نیست — تازه‌سازی کنید'},
  'No subscription to restore': {
    'ru': 'Нет подписки для восстановления', 'es': 'No hay suscripción que restaurar',
    'fr': 'Aucun abonnement à restaurer', 'fa': 'اشتراکی برای بازیابی نیست'},
  'None yet — check a running app below': {
    'ru': 'Пока нет — проверьте запущенное приложение ниже',
    'es': 'Ninguna aún — revisa una app en ejecución abajo',
    'fr': 'Aucune pour l\'instant — vérifiez une app en cours ci-dessous',
    'fa': 'هنوز هیچ‌کدام — برنامه در حال اجرا را پایین ببینید'},
  'None yet — check apps below': {
    'ru': 'Пока нет — проверьте приложения ниже',
    'es': 'Ninguna aún — revisa las apps abajo',
    'fr': 'Aucune pour l\'instant — vérifiez les apps ci-dessous',
    'fa': 'هنوز هیچ‌کدام — برنامه‌ها را پایین ببینید'},
  'Not connected': {
    'ru': 'Не подключено', 'es': 'No conectado',
    'fr': 'Non connecté', 'fa': 'متصل نیست'},
  'Not selected': {
    'ru': 'Не выбрано', 'es': 'No seleccionado',
    'fr': 'Non sélectionné', 'fa': 'انتخاب نشده'},
  'Obfuscation': {
    'ru': 'Обфускация', 'es': 'Ofuscación', 'fr': 'Obfuscation', 'fa': 'مبهم‌سازی'},
  'Offline': {
    'ru': 'Офлайн', 'es': 'Sin conexión', 'fr': 'Hors ligne', 'fa': 'آفلاین'},
  'On': {
    'ru': 'Вкл', 'es': 'Sí', 'fr': 'Oui', 'fa': 'روشن'},
  'Only selected use VPN': {
    'ru': 'Только выбранные через VPN', 'es': 'Solo las seleccionadas usan VPN',
    'fr': 'Seules les sélectionnées passent par le VPN', 'fa': 'فقط انتخاب‌شده‌ها از VPN'},
  'Open the node list; each shows latency and load. Tap one to switch; your choice is remembered.': {
    'ru': 'Откройте список узлов — у каждого видны задержка и нагрузка. Нажмите для переключения; выбор запоминается.',
    'es': 'Abre la lista de nodos; cada uno muestra latencia y carga. Toca uno para cambiar; tu elección se recuerda.',
    'fr': 'Ouvrez la liste des nœuds ; chacun affiche latence et charge. Touchez-en un pour changer ; votre choix est mémorisé.',
    'fa': 'فهرست گره‌ها را باز کنید؛ هرکدام تأخیر و بار را نشان می‌دهد. برای تعویض یکی را بزنید؛ انتخاب شما حفظ می‌شود.'},
  'Outside China': {
    'ru': 'Вне Китая', 'es': 'Fuera de China',
    'fr': 'Hors de Chine', 'fa': 'خارج از چین'},
  'Overseas': {
    'ru': 'За рубежом', 'es': 'Internacional', 'fr': 'International', 'fa': 'خارجی'},
  'Password': {
    'ru': 'Пароль', 'es': 'Contraseña', 'fr': 'Mot de passe', 'fa': 'رمز عبور'},
  'Password (min 6)': {
    'ru': 'Пароль (мин. 6)', 'es': 'Contraseña (mín. 6)',
    'fr': 'Mot de passe (min 6)', 'fa': 'رمز عبور (حداقل ۶)'},
  'Password must be at least 6 chars': {
    'ru': 'Пароль должен быть не короче 6 символов', 'es': 'La contraseña debe tener al menos 6 caracteres',
    'fr': 'Le mot de passe doit faire au moins 6 caractères', 'fa': 'رمز عبور باید حداقل ۶ کاراکتر باشد'},
  'Payment method': {
    'ru': 'Способ оплаты', 'es': 'Método de pago',
    'fr': 'Moyen de paiement', 'fa': 'روش پرداخت'},
  'Per-app proxy': {
    'ru': 'Прокси по приложениям', 'es': 'Proxy por app',
    'fr': 'Proxy par app', 'fa': 'پراکسی هر برنامه'},
  'Playing…': {
    'ru': 'Воспроизведение…', 'es': 'Reproduciendo…',
    'fr': 'Lecture…', 'fa': 'در حال پخش…'},
  'Please subscribe on the \${Brand.appName} website to continue': {
    'ru': 'Чтобы продолжить, оформите подписку на сайте \${Brand.appName}',
    'es': 'Suscríbete en la web de \${Brand.appName} para continuar',
    'fr': 'Abonnez-vous sur le site \${Brand.appName} pour continuer',
    'fa': 'برای ادامه در سایت \${Brand.appName} اشتراک بگیرید'},
  'Premium': {
    'ru': 'Premium', 'es': 'Premium', 'fr': 'Premium', 'fa': 'Premium'},
  'Premium left ': {
    'ru': 'Осталось Premium ', 'es': 'Premium restante ',
    'fr': 'Premium restant ', 'fa': 'Premium باقی '},
  'Privacy Policy': {
    'ru': 'Политика конфиденциальности', 'es': 'Política de privacidad',
    'fr': 'Politique de confidentialité', 'fa': 'حریم خصوصی'},
  'Profile': {
    'ru': 'Профиль', 'es': 'Perfil', 'fr': 'Profil', 'fa': 'پروفایل'},
  'Protected': {
    'ru': 'Защищено', 'es': 'Protegido', 'fr': 'Protégé', 'fa': 'محافظت‌شده'},
  'Protocol': {
    'ru': 'Протокол', 'es': 'Protocolo', 'fr': 'Protocole', 'fa': 'پروتکل'},
  'Proxy list': {
    'ru': 'Список прокси', 'es': 'Lista de proxy',
    'fr': 'Liste proxy', 'fa': 'فهرست پراکسی'},
  'Purchase failed': {
    'ru': 'Покупка не удалась', 'es': 'Compra fallida',
    'fr': 'Achat échoué', 'fa': 'خرید ناموفق'},
  'Reconnect or switch nodes; if a node shows "timeout", pick another.': {
    'ru': 'Переподключитесь или смените узел; если узел показывает «timeout», выберите другой.',
    'es': 'Reconecta o cambia de nodo; si un nodo muestra "timeout", elige otro.',
    'fr': 'Reconnectez-vous ou changez de nœud ; si un nœud affiche "timeout", choisissez-en un autre.',
    'fa': 'دوباره وصل شوید یا گره را عوض کنید؛ اگر گرهی «timeout» نشان داد، دیگری را برگزینید.'},
  'Referral code applied 🎉': {
    'ru': 'Реферальный код применён 🎉', 'es': 'Código de referido aplicado 🎉',
    'fr': 'Code de parrainage appliqué 🎉', 'fa': 'کد معرفی اعمال شد 🎉'},
  'Referred by: \$_referredBy': {
    'ru': 'Приглашён: \$_referredBy', 'es': 'Referido por: \$_referredBy',
    'fr': 'Parrainé par : \$_referredBy', 'fa': 'معرف: \$_referredBy'},
  'Refresh': {
    'ru': 'Обновить', 'es': 'Actualizar', 'fr': 'Actualiser', 'fa': 'تازه‌سازی'},
  'Relay over 443': {
    'ru': 'Ретранслятор через 443', 'es': 'Relay por 443',
    'fr': 'Relais via 443', 'fa': 'رله روی ۴۴۳'},
  'Renew': {
    'ru': 'Продлить', 'es': 'Renovar', 'fr': 'Renouveler', 'fa': 'تمدید'},
  'Renew →': {
    'ru': 'Продлить →', 'es': 'Renovar →', 'fr': 'Renouveler →', 'fa': 'تمدید ←'},
  'Resend': {
    'ru': 'Отправить снова', 'es': 'Reenviar', 'fr': 'Renvoyer', 'fa': 'ارسال مجدد'},
  'Resolve all domains through the tunnel (reconnect to apply)': {
    'ru': 'Резолвить все домены через туннель (переподключитесь)',
    'es': 'Resolver todos los dominios por el túnel (reconecta para aplicar)',
    'fr': 'Résoudre tous les domaines via le tunnel (reconnectez pour appliquer)',
    'fa': 'همه دامنه‌ها از تونل resolve شوند (برای اعمال دوباره وصل شوید)'},
  'Restore Purchases': {
    'ru': 'Восстановить покупки', 'es': 'Restaurar compras',
    'fr': 'Restaurer les achats', 'fa': 'بازیابی خریدها'},
  'Retry': {
    'ru': 'Повторить', 'es': 'Reintentar', 'fr': 'Réessayer', 'fa': 'تلاش مجدد'},
  'Return fake IPs & route by domain; faster (1024-entry cache, reconnect to apply)': {
    'ru': 'Возвращать фейковые IP и маршрутизировать по домену; быстрее (кэш 1024, переподключитесь)',
    'es': 'Devuelve IPs falsas y enruta por dominio; más rápido (caché de 1024, reconecta para aplicar)',
    'fr': 'Renvoie des IP factices et route par domaine ; plus rapide (cache 1024, reconnectez pour appliquer)',
    'fa': 'IP جعلی برمی‌گرداند و بر اساس دامنه مسیریابی می‌کند؛ سریع‌تر (کش ۱۰۲۴تایی، برای اعمال دوباره وصل شوید)'},
  'Running apps': {
    'ru': 'Запущенные приложения', 'es': 'Apps en ejecución',
    'fr': 'Apps en cours', 'fa': 'برنامه‌های در حال اجرا'},
  'Search apps': {
    'ru': 'Поиск приложений', 'es': 'Buscar apps',
    'fr': 'Rechercher des apps', 'fa': 'جستجوی برنامه‌ها'},
  'Secure DNS': {
    'ru': 'Безопасный DNS', 'es': 'DNS seguro', 'fr': 'DNS sécurisé', 'fa': 'DNS امن'},
  'Security': {
    'ru': 'Безопасность', 'es': 'Seguridad', 'fr': 'Sécurité', 'fa': 'امنیت'},
  'Selected (\${chosen.length + missing.length})': {
    'ru': 'Выбрано (\${chosen.length + missing.length})', 'es': 'Seleccionadas (\${chosen.length + missing.length})',
    'fr': 'Sélectionnées (\${chosen.length + missing.length})', 'fa': 'انتخاب‌شده (\${chosen.length + missing.length})'},
  'Selected go direct': {
    'ru': 'Выбранные идут напрямую', 'es': 'Las seleccionadas van directas',
    'fr': 'Les sélectionnées passent en direct', 'fa': 'انتخاب‌شده‌ها مستقیم'},
  'Send code': {
    'ru': 'Отправить код', 'es': 'Enviar código',
    'fr': 'Envoyer le code', 'fa': 'ارسال کد'},
  'Servers': {
    'ru': 'Серверы', 'es': 'Servidores', 'fr': 'Serveurs', 'fa': 'سرورها'},
  'Settings': {
    'ru': 'Настройки', 'es': 'Ajustes', 'fr': 'Réglages', 'fa': 'تنظیمات'},
  'Share': {
    'ru': 'Поделиться', 'es': 'Compartir', 'fr': 'Partager', 'fa': 'اشتراک‌گذاری'},
  'Shows running apps with a window. Don\'t see it? Open the app, then Refresh.': {
    'ru': 'Показаны запущенные приложения с окном. Не видите нужное? Откройте его, затем нажмите «Обновить».',
    'es': 'Muestra apps en ejecución con ventana. ¿No la ves? Abre la app y pulsa Actualizar.',
    'fr': 'Affiche les apps en cours avec fenêtre. Vous ne la voyez pas ? Ouvrez l\'app puis Actualiser.',
    'fa': 'برنامه‌های در حال اجرا با پنجره را نشان می‌دهد. نمی‌بینید؟ برنامه را باز کنید سپس تازه‌سازی.'},
  'Sign in': {
    'ru': 'Войти', 'es': 'Iniciar sesión', 'fr': 'Se connecter', 'fa': 'ورود'},
  'Sign in / Sign up': {
    'ru': 'Вход / Регистрация', 'es': 'Entrar / Registrarse',
    'fr': 'Connexion / Inscription', 'fa': 'ورود / ثبت‌نام'},
  'Sign in instantly with your Google account': {
    'ru': 'Мгновенный вход через аккаунт Google', 'es': 'Entra al instante con tu cuenta de Google',
    'fr': 'Connexion instantanée avec votre compte Google', 'fa': 'ورود فوری با حساب گوگل'},
  'Sign in to get started': {
    'ru': 'Войдите, чтобы начать', 'es': 'Inicia sesión para empezar',
    'fr': 'Connectez-vous pour commencer', 'fa': 'برای شروع وارد شوید'},
  'Sign in with Google': {
    'ru': 'Войти через Google', 'es': 'Entrar con Google',
    'fr': 'Se connecter avec Google', 'fa': 'ورود با گوگل'},
  'Sign out': {
    'ru': 'Выйти', 'es': 'Cerrar sesión', 'fr': 'Se déconnecter', 'fa': 'خروج'},
  'Sign out of this account?': {
    'ru': 'Выйти из этого аккаунта?', 'es': '¿Cerrar sesión de esta cuenta?',
    'fr': 'Se déconnecter de ce compte ?', 'fa': 'از این حساب خارج شوید؟'},
  'Sign up': {
    'ru': 'Регистрация', 'es': 'Registrarse', 'fr': 'S\'inscrire', 'fa': 'ثبت‌نام'},
  'Signed up! Check your email to confirm, then sign in': {
    'ru': 'Готово! Проверьте email для подтверждения, затем войдите',
    'es': '¡Registrado! Revisa tu email para confirmar y luego inicia sesión',
    'fr': 'Inscrit ! Vérifiez votre email pour confirmer, puis connectez-vous',
    'fa': 'ثبت‌نام شد! برای تأیید ایمیل‌تان را چک کنید، سپس وارد شوید'},
  'Smart': {
    'ru': 'Умный', 'es': 'Smart', 'fr': 'Smart', 'fa': 'هوشمند'},
  'Smart keeps mainland-China traffic direct and routes overseas via VPN. Global routes everything.': {
    'ru': 'Smart пропускает трафик материкового Китая напрямую, а зарубежный — через VPN. Global направляет всё.',
    'es': 'Smart envía el tráfico de China continental directo y el internacional por VPN. Global enruta todo.',
    'fr': 'Smart laisse le trafic de Chine continentale en direct et route l\'international via VPN. Global route tout.',
    'fa': 'Smart ترافیک سرزمین اصلی چین را مستقیم و خارجی را از VPN عبور می‌دهد. Global همه را می‌فرستد.'},
  'Smart mode': {
    'ru': 'Умный режим', 'es': 'Modo smart', 'fr': 'Mode smart', 'fa': 'حالت هوشمند'},
  'Smart routing': {
    'ru': 'Умная маршрутизация', 'es': 'Enrutado inteligente',
    'fr': 'Routage intelligent', 'fa': 'مسیریابی هوشمند'},
  'Smart vs Global': {
    'ru': 'Smart или Global', 'es': 'Smart vs Global',
    'fr': 'Smart vs Global', 'fa': 'Smart در برابر Global'},
  'Static IP': {
    'ru': 'Статический IP', 'es': 'IP estática',
    'fr': 'IP statique', 'fa': 'IP ثابت'},
  'Stopping': {
    'ru': 'Остановка', 'es': 'Deteniendo', 'fr': 'Arrêt', 'fa': 'در حال توقف'},
  'Stored locally only, bucketed by UTC day; never uploaded.': {
    'ru': 'Хранится только локально, по дням UTC; никогда не выгружается.',
    'es': 'Solo se guarda localmente, agrupado por día UTC; nunca se sube.',
    'fr': 'Stocké localement uniquement, par jour UTC ; jamais envoyé.',
    'fa': 'فقط به‌صورت محلی و بر اساس روز UTC ذخیره می‌شود؛ هرگز آپلود نمی‌شود.'},
  'Strict routing: block any traffic escaping the tunnel (reconnect to apply)': {
    'ru': 'Строгая маршрутизация: блокировать трафик вне туннеля (переподключитесь)',
    'es': 'Enrutado estricto: bloquea el tráfico que sale del túnel (reconecta para aplicar)',
    'fr': 'Routage strict : bloque le trafic échappant au tunnel (reconnectez pour appliquer)',
    'fa': 'مسیریابی سخت‌گیرانه: مسدود کردن ترافیک خارج از تونل (برای اعمال دوباره وصل شوید)'},
  'Strict routing: block traffic escaping the tunnel (reconnect to apply)': {
    'ru': 'Строгая маршрутизация: блокировать трафик вне туннеля (переподключитесь)',
    'es': 'Enrutado estricto: bloquea tráfico fuera del túnel (reconecta para aplicar)',
    'fr': 'Routage strict : bloque le trafic hors du tunnel (reconnectez pour appliquer)',
    'fa': 'مسیریابی سخت‌گیرانه: مسدود کردن ترافیک خارج از تونل (برای اعمال دوباره وصل شوید)'},
  'Subscribe': {
    'ru': 'Подписаться', 'es': 'Suscribirse', 'fr': 'S\'abonner', 'fa': 'اشتراک'},
  'Subscribe · Coming soon': {
    'ru': 'Подписка · Скоро', 'es': 'Suscribirse · Próximamente',
    'fr': 'S\'abonner · Bientôt', 'fa': 'اشتراک · به‌زودی'},
  'Subscriptions unavailable, please retry': {
    'ru': 'Подписки недоступны, повторите', 'es': 'Suscripciones no disponibles, reintenta',
    'fr': 'Abonnements indisponibles, réessayez', 'fa': 'اشتراک در دسترس نیست، دوباره تلاش کنید'},
  'System': {
    'ru': 'Как в системе', 'es': 'Sistema', 'fr': 'Système', 'fa': 'سیستم'},
  'Tap "Watch ads"; after about 50s of viewing you get extra free minutes.': {
    'ru': 'Нажмите «Смотреть рекламу»; примерно через 50 сек. просмотра вы получите бесплатные минуты.',
    'es': 'Toca "Ver anuncios"; tras unos 50 s de visionado obtienes minutos gratis.',
    'fr': 'Touchez « Regarder des pubs » ; après ~50 s de visionnage, vous gagnez des minutes gratuites.',
    'fa': '«تماشای تبلیغ» را بزنید؛ بعد از حدود ۵۰ ثانیه تماشا، دقایق رایگان می‌گیرید.'},
  'Tap here to open our web Help Center and submit a request on the support page.': {
    'ru': 'Нажмите, чтобы открыть справочный центр и оставить заявку в поддержку.',
    'es': 'Toca aquí para abrir el centro de ayuda web y enviar una solicitud de soporte.',
    'fr': 'Touchez ici pour ouvrir le centre d\'aide web et soumettre une demande.',
    'fa': 'اینجا بزنید تا مرکز راهنمای وب باز شود و درخواست پشتیبانی ثبت کنید.'},
  'Tap the big button on the home screen. "Auto" picks the fastest, least-busy node.': {
    'ru': 'Нажмите большую кнопку на главном экране. «Авто» выберет самый быстрый и свободный узел.',
    'es': 'Toca el botón grande de la pantalla principal. "Auto" elige el nodo más rápido y libre.',
    'fr': 'Touchez le gros bouton de l\'accueil. « Auto » choisit le nœud le plus rapide et libre.',
    'fa': 'دکمه بزرگ صفحه اصلی را بزنید. «خودکار» سریع‌ترین و خلوت‌ترین گره را برمی‌گزیند.'},
  'Tap the ring to accelerate': {
    'ru': 'Нажмите на кольцо для ускорения', 'es': 'Toca el anillo para acelerar',
    'fr': 'Touchez l\'anneau pour accélérer', 'fa': 'برای شتاب روی حلقه بزنید'},
  'Tap to connect': {
    'ru': 'Нажмите для подключения', 'es': 'Toca para conectar',
    'fr': 'Touchez pour connecter', 'fa': 'برای اتصال بزنید'},
  'Terms': {
    'ru': 'Условия', 'es': 'Términos', 'fr': 'Conditions', 'fa': 'شرایط'},
  'Terms of Service': {
    'ru': 'Условия использования', 'es': 'Términos de servicio',
    'fr': 'Conditions d\'utilisation', 'fa': 'شرایط خدمات'},
  'Terms of Use': {
    'ru': 'Условия использования', 'es': 'Términos de uso',
    'fr': 'Conditions d\'utilisation', 'fa': 'شرایط استفاده'},
  'This will disconnect the VPN and exit the app.': {
    'ru': 'VPN отключится и приложение закроется.', 'es': 'Esto desconectará la VPN y cerrará la app.',
    'fr': 'Cela déconnectera le VPN et fermera l\'app.', 'fa': 'VPN قطع و برنامه بسته می‌شود.'},
  'To watch an ad, connect a free node first — ads download in the background once connected.': {
    'ru': 'Чтобы посмотреть рекламу, сначала подключите бесплатный узел — реклама загрузится в фоне.',
    'es': 'Para ver un anuncio, conecta primero un nodo gratis — los anuncios se descargan en segundo plano.',
    'fr': 'Pour voir une pub, connectez d\'abord un nœud gratuit — les pubs se téléchargent en arrière-plan.',
    'fa': 'برای تماشای تبلیغ اول یک گره رایگان وصل کنید — تبلیغ‌ها پس از اتصال در پس‌زمینه دانلود می‌شوند.'},
  'Today': {
    'ru': 'Сегодня', 'es': 'Hoy', 'fr': 'Aujourd\'hui', 'fa': 'امروز'},
  'Traffic': {
    'ru': 'Трафик', 'es': 'Tráfico', 'fr': 'Trafic', 'fa': 'ترافیک'},
  'Traffic stats': {
    'ru': 'Статистика трафика', 'es': 'Estadísticas de tráfico',
    'fr': 'Stats de trafic', 'fa': 'آمار ترافیک'},
  'Tunnel': {
    'ru': 'Туннель', 'es': 'Túnel', 'fr': 'Tunnel', 'fa': 'تونل'},
  'Type DELETE to confirm:': {
    'ru': 'Введите DELETE для подтверждения:', 'es': 'Escribe DELETE para confirmar:',
    'fr': 'Tapez DELETE pour confirmer :', 'fa': 'برای تأیید DELETE بنویسید:'},
  'Unlimited': {
    'ru': 'Безлимит', 'es': 'Ilimitado', 'fr': 'Illimité', 'fa': 'نامحدود'},
  'Unlimited premium · ad-free · 8 devices': {
    'ru': 'Безлимитный Premium · без рекламы · 8 устройств',
    'es': 'Premium ilimitado · sin anuncios · 8 dispositivos',
    'fr': 'Premium illimité · sans pubs · 8 appareils',
    'fa': 'Premium نامحدود · بدون تبلیغ · ۸ دستگاه'},
  'Unlimited premium · ad-free · faster': {
    'ru': 'Безлимитный Premium · без рекламы · быстрее',
    'es': 'Premium ilimitado · sin anuncios · más rápido',
    'fr': 'Premium illimité · sans pubs · plus rapide',
    'fa': 'Premium نامحدود · بدون تبلیغ · سریع‌تر'},
  'Unlimited time · All nodes · No ads': {
    'ru': 'Безлимитное время · Все узлы · Без рекламы',
    'es': 'Tiempo ilimitado · Todos los nodos · Sin anuncios',
    'fr': 'Temps illimité · Tous les nœuds · Sans pubs',
    'fa': 'زمان نامحدود · همه گره‌ها · بدون تبلیغ'},
  'Unlock full speed & all nodes': {
    'ru': 'Полная скорость и все узлы', 'es': 'Desbloquea máxima velocidad y todos los nodos',
    'fr': 'Débloquez pleine vitesse & tous les nœuds', 'fa': 'حداکثر سرعت و همه گره‌ها را باز کنید'},
  'Up': {
    'ru': 'Отдача', 'es': 'Subida', 'fr': 'Montant', 'fa': 'آپلود'},
  'Update available': {
    'ru': 'Доступно обновление', 'es': 'Actualización disponible',
    'fr': 'Mise à jour disponible', 'fa': 'به‌روزرسانی موجود است'},
  'Update now': {
    'ru': 'Обновить сейчас', 'es': 'Actualizar ahora',
    'fr': 'Mettre à jour', 'fa': 'همین حالا به‌روزرسانی'},
  'Update →': {
    'ru': 'Обновить →', 'es': 'Actualizar →', 'fr': 'Mettre à jour →', 'fa': 'به‌روزرسانی ←'},
  'Upgrade': {
    'ru': 'Улучшить', 'es': 'Mejorar', 'fr': 'Améliorer', 'fa': 'ارتقا'},
  'Upgrade to Premium': {
    'ru': 'Перейти на Premium', 'es': 'Mejorar a Premium',
    'fr': 'Passer à Premium', 'fa': 'ارتقا به Premium'},
  'Use a free server': {
    'ru': 'Использовать бесплатный сервер', 'es': 'Usar un servidor gratuito',
    'fr': 'Utiliser un serveur gratuit', 'fa': 'استفاده از سرور رایگان'},
  'Used up': {
    'ru': 'Израсходовано', 'es': 'Agotado', 'fr': 'Épuisé', 'fa': 'تمام شد'},
  'VIP': {
    'ru': 'VIP', 'es': 'VIP', 'fr': 'VIP', 'fa': 'VIP'},
  'Verify & sign in': {
    'ru': 'Подтвердить и войти', 'es': 'Verificar y entrar',
    'fr': 'Vérifier & se connecter', 'fa': 'تأیید و ورود'},
  'Version': {
    'ru': 'Версия', 'es': 'Versión', 'fr': 'Version', 'fa': 'نسخه'},
  'Version v\$version is available. Update now for the latest fixes and improvements.': {
    'ru': 'Доступна версия v\$version. Обновите для последних исправлений и улучшений.',
    'es': 'La versión v\$version está disponible. Actualiza para las últimas correcciones y mejoras.',
    'fr': 'La version v\$version est disponible. Mettez à jour pour les derniers correctifs.',
    'fa': 'نسخه v\$version منتشر شد. برای آخرین اصلاحات و بهبودها به‌روزرسانی کنید.'},
  'WeChat': {
    'ru': 'WeChat', 'es': 'WeChat', 'fr': 'WeChat', 'fa': 'WeChat'},
  'WeChat Pay': {
    'ru': 'WeChat Pay', 'es': 'WeChat Pay', 'fr': 'WeChat Pay', 'fa': 'WeChat Pay'},
  'Website': {
    'ru': 'Сайт', 'es': 'Web', 'fr': 'Site web', 'fa': 'وب‌سایت'},
  'Welcome to Premium 🎉': {
    'ru': 'Добро пожаловать в Premium 🎉', 'es': '¡Bienvenido a Premium! 🎉',
    'fr': 'Bienvenue dans Premium 🎉', 'fa': 'به Premium خوش آمدید 🎉'},
  'What is the free trial?': {
    'ru': 'Что такое бесплатный пробный период?', 'es': '¿Qué es la prueba gratis?',
    'fr': 'Qu\'est-ce que l\'essai gratuit ?', 'fa': 'دوره رایگان چیست؟'},
  'When a friend first pays, you get bonus time: 1 mo → 3 d · 1 qtr → 10 d · 1 yr → 30 d': {
    'ru': 'Когда друг впервые платит, вы получаете бонус: 1 мес → 3 д · 1 кв → 10 д · 1 год → 30 д',
    'es': 'Cuando un amigo paga por primera vez, ganas tiempo: 1 mes → 3 d · 1 trim. → 10 d · 1 año → 30 d',
    'fr': 'Quand un ami paie pour la 1re fois, vous gagnez du temps : 1 mois → 3 j · 1 trim. → 10 j · 1 an → 30 j',
    'fa': 'وقتی دوست شما اولین بار پرداخت کند، زمان جایزه می‌گیرید: ۱ ماه → ۳ روز · ۱ فصل → ۱۰ روز · ۱ سال → ۳۰ روز'},
  'You reached the daily free-data threshold. It resets tomorrow, or upgrade for unlimited data.': {
    'ru': 'Вы достигли дневного лимита бесплатных данных. Сброс завтра — или перейдите на безлимит.',
    'es': 'Llegaste al límite diario de datos gratis. Se reinicia mañana, o mejora para datos ilimitados.',
    'fr': 'Vous avez atteint le quota quotidien gratuit. Réinitialisation demain, ou passez en illimité.',
    'fa': 'به سقف روزانه داده رایگان رسیدید. فردا بازنشانی می‌شود، یا برای داده نامحدود ارتقا دهید.'},
  'Your invite code': {
    'ru': 'Ваш код приглашения', 'es': 'Tu código de invitación',
    'fr': 'Votre code d\'invitation', 'fa': 'کد دعوت شما'},
  'Your subscription expires in \$days days': {
    'ru': 'Подписка истекает через \$days д.', 'es': 'Tu suscripción vence en \$days días',
    'fr': 'Votre abonnement expire dans \$days jours', 'fa': 'اشتراک شما \$days روز دیگر تمام می‌شود'},
  'Your subscription expires today — please renew': {
    'ru': 'Подписка истекает сегодня — продлите её', 'es': 'Tu suscripción vence hoy — renueva',
    'fr': 'Votre abonnement expire aujourd\'hui — renouvelez', 'fa': 'اشتراک شما امروز تمام می‌شود — تمدید کنید'},
  'Your version is outdated. Please update to v\$version to continue.': {
    'ru': 'Ваша версия устарела. Обновите до v\$version, чтобы продолжить.',
    'es': 'Tu versión está desactualizada. Actualiza a v\$version para continuar.',
    'fr': 'Votre version est obsolète. Passez à v\$version pour continuer.',
    'fa': 'نسخه شما قدیمی است. برای ادامه به v\$version به‌روزرسانی کنید.'},
  'e.g. MX7K9P': {
    'ru': 'напр. MX7K9P', 'es': 'p. ej. MX7K9P',
    'fr': 'ex. MX7K9P', 'fa': 'مثلاً MX7K9P'},
  'every 3 months, auto-renews': {
    'ru': 'каждые 3 месяца, автопродление', 'es': 'cada 3 meses, se renueva auto',
    'fr': 'tous les 3 mois, renouvellement auto', 'fa': 'هر ۳ ماه، تمدید خودکار'},
  'every 6 months, auto-renews': {
    'ru': 'каждые 6 месяцев, автопродление', 'es': 'cada 6 meses, se renueva auto',
    'fr': 'tous les 6 mois, renouvellement auto', 'fa': 'هر ۶ ماه، تمدید خودکار'},
  'mo': {
    'ru': 'мес', 'es': 'mes', 'fr': 'mois', 'fa': 'ماه'},
  'per month, auto-renews': {
    'ru': 'в месяц, автопродление', 'es': 'al mes, se renueva auto',
    'fr': 'par mois, renouvellement auto', 'fa': 'در ماه، تمدید خودکار'},
  'per year, auto-renews': {
    'ru': 'в год, автопродление', 'es': 'al año, se renueva auto',
    'fr': 'par an, renouvellement auto', 'fa': 'در سال، تمدید خودکار'},
  'reading…': {
    'ru': 'чтение…', 'es': 'leyendo…', 'fr': 'lecture…', 'fa': 'در حال خواندن…'},
  'save': {
    'ru': 'экономия', 'es': 'ahorra', 'fr': 'économisez', 'fa': 'صرفه‌جویی'},
  '✦ Premium': {
    'ru': '✦ Premium', 'es': '✦ Premium', 'fr': '✦ Premium', 'fa': '✦ Premium'},
  // ── 官网支付引导行（会员页底部）──
  "Can't find your payment method? ": {
    'ru': 'Нет вашего способа оплаты? ', 'es': '¿No encuentras tu método de pago? ',
    'fr': 'Moyen de paiement introuvable ? ', 'fa': 'روش پرداخت خود را پیدا نمی‌کنید؟ '},
  'pay on our website': {
    'ru': 'оплатите на сайте', 'es': 'paga en nuestra web',
    'fr': 'payez sur notre site', 'fa': 'در وب‌سایت ما پرداخت کنید'},
  'Pay on our website →': {
    'ru': 'Оплатить на сайте →', 'es': 'Pagar en la web →',
    'fr': 'Payer sur le site →', 'fa': 'پرداخت در وب‌سایت ←'},
  'Not auto-renewed · one-time purchase': {
    'ru': 'Без автопродления · разовая покупка', 'es': 'Sin renovación auto · compra única',
    'fr': 'Sans renouvellement auto · achat unique', 'fa': 'بدون تمدید خودکار · خرید یک‌باره'},
};
