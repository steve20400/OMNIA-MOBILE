package dev.omnia.mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log

// La lecture qui continue écran verrouillé : un son, ou une vidéo écoutée
// sans l'image.
//
// Le son est joué par mpv, dans le moteur Flutter : ce service ne lit rien
// lui-même. Il dit à Android qu'une lecture est en cours — sans quoi le
// système gèle ou tue une application passée en arrière-plan, et le son
// s'arrête peu après le verrouillage —, montre la notification de lecture,
// et reçoit les touches de la notification, de l'écran verrouillé et d'un
// casque. Il les renvoie à Flutter, où elles passent par le bus de
// commandes comme un toucher dans l'application.
class BackgroundPlaybackService : Service() {

    // Ce que Flutter demande d'afficher, textes traduits compris.
    data class Session(
        val title: String,
        val text: String,
        val playing: Boolean,
        val positionMs: Long,
        val durationMs: Long,
        val speed: Float,
        val canSkip: Boolean,
        val channelName: String,
        val playLabel: String,
        val pauseLabel: String,
        val previousLabel: String,
        val nextLabel: String,
        val closeLabel: String
    )

    companion object {
        private const val ACTION_SHOW = "dev.omnia.mobile.PLAYBACK_SHOW"
        private const val ACTION_MEDIA = "dev.omnia.mobile.PLAYBACK_MEDIA"
        private const val EXTRA_MEDIA = "media"

        private const val CHANNEL_ID = "omnia_playback"
        private const val NOTIFICATION_ID = 4202

        // Garde-fou du verrou de veille : renouvelé à chaque nouvel état, il
        // ne peut pas rester pris indéfiniment si Flutter cesse de parler.
        private const val WAKE_TIMEOUT_MS = 4L * 60 * 60 * 1000

        // Dernière session reçue de Flutter.
        @Volatile private var session: Session? = null

        // Le service en marche, s'il y en a un.
        @Volatile private var instance: BackgroundPlaybackService? = null

        // Vers Flutter : posé par MainActivity tant que son moteur vit.
        @Volatile var onAction: ((String, Long?) -> Unit)? = null

        // Montre ou met à jour la notification de lecture. Appelé sur le fil
        // principal, comme tout gestionnaire de canal.
        //
        // Rend false quand Android refuse de démarrer le service : depuis
        // Android 12, une application déjà passée en arrière-plan ne le peut
        // plus. La lecture continue alors, sans garantie.
        fun show(context: Context, next: Session): Boolean {
            session = next
            instance?.let {
                it.render()
                return true
            }
            val intent = Intent(context, BackgroundPlaybackService::class.java)
                .setAction(ACTION_SHOW)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (e: Exception) {
                Log.w("OMNIA", "Notification de lecture refusée : $e")
                false
            }
        }

        // Retire la notification et rend la main au système.
        fun hide() {
            session = null
            instance?.shutDown()
        }
    }

    private var mediaSession: MediaSession? = null

    private val wakeLock: PowerManager.WakeLock by lazy {
        (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "OMNIA:lecture")
            .apply { setReferenceCounted(false) }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        mediaSession = MediaSession(this, "OMNIA").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = send("play", null)
                override fun onPause() = send("pause", null)
                override fun onSkipToNext() = send("next", null)
                override fun onSkipToPrevious() = send("previous", null)
                override fun onStop() = send("stop", null)
                override fun onSeekTo(pos: Long) = send("seek", pos)
            })
            // Sans effet depuis Android 8, indispensable avant : sans ces
            // drapeaux, les touches d'un casque n'arrivent pas.
            @Suppress("DEPRECATION")
            setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_MEDIA) {
            intent.getStringExtra(EXTRA_MEDIA)?.let { send(it, null) }
        }
        // La notification d'abord, à chaque démarrage : le système tue un
        // service de premier plan qui tarde à en montrer une.
        if (!render()) shutDown()
        return START_NOT_STICKY
    }

    // L'utilisateur a retiré OMNIA de la liste des applications récentes :
    // l'écran de lecture et son moteur Flutter partent avec. Le son, joué par
    // mpv dans ce même processus, continuerait pourtant — et Android garde en
    // vie un processus qui a un service au premier plan. Plus rien ne
    // pourrait l'arrêter : il s'arrête avec le processus.
    override fun onTaskRemoved(rootIntent: Intent?) {
        shutDown()
        super.onTaskRemoved(rootIntent)
        android.os.Process.killProcess(android.os.Process.myPid())
    }

    override fun onDestroy() {
        releaseWake()
        mediaSession?.release()
        mediaSession = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    // Une touche de la notification, de l'écran verrouillé ou d'un casque.
    private fun send(media: String, position: Long?) {
        val target = onAction
        if (target == null) {
            // Flutter n'est plus là : plus rien ne joue, la notification n'a
            // plus de raison d'être.
            shutDown()
            return
        }
        target(media, position)
    }

    // Affiche la session courante : notification, écran verrouillé, verrou
    // de veille. Rend false quand il n'y a rien à afficher.
    fun render(): Boolean {
        val s = session ?: return false
        val media = mediaSession ?: return false
        media.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, s.title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, s.text)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, s.durationMs)
                .build()
        )
        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_STOP
        if (s.canSkip) {
            actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS
        }
        // La position est datée : le système la fait avancer seul, au rythme
        // de la vitesse de lecture, sans que Flutter la renvoie sans cesse.
        media.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(
                    if (s.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    s.positionMs,
                    if (s.playing) s.speed else 0f,
                    SystemClock.elapsedRealtime()
                )
                .build()
        )

        val notification = buildNotification(s, media)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Lecture au premier plan refusée : $e")
            return false
        }

        // Le processeur reste éveillé pendant la lecture, écran éteint : mpv
        // décode le son à l'avance. En pause, plus rien ne le justifie.
        if (s.playing) holdWake() else releaseWake()
        return true
    }

    fun shutDown() {
        releaseWake()
        mediaSession?.isActive = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        // Un nouvel affichage démarrera un nouveau service, plutôt que de
        // ranimer celui qui s'arrête.
        if (instance === this) instance = null
        stopSelf()
    }

    private fun holdWake() {
        try {
            wakeLock.acquire(WAKE_TIMEOUT_MS)
        } catch (e: Exception) {
            Log.w("OMNIA", "Verrou de veille refusé : $e")
        }
    }

    private fun releaseWake() {
        try {
            if (wakeLock.isHeld) wakeLock.release()
        } catch (e: Exception) {
            Log.w("OMNIA", "Libération du verrou de veille : $e")
        }
    }

    private fun buildNotification(s: Session, media: MediaSession): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                s.channelName,
                NotificationManager.IMPORTANCE_LOW
            )
            channel.setShowBadge(false)
            getSystemService(NotificationManager::class.java)
                ?.createNotificationChannel(channel)
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        // Précédent, lecture ou pause, suivant : les trois de la vue
        // compacte. Fermer, en plus, dans la vue dépliée.
        val compact = mutableListOf<Int>()
        var index = 0
        if (s.canSkip) {
            builder.addAction(action(android.R.drawable.ic_media_previous, s.previousLabel, "previous"))
            compact += index++
        }
        builder.addAction(
            if (s.playing) {
                action(android.R.drawable.ic_media_pause, s.pauseLabel, "pause")
            } else {
                action(android.R.drawable.ic_media_play, s.playLabel, "play")
            }
        )
        compact += index++
        if (s.canSkip) {
            builder.addAction(action(android.R.drawable.ic_media_next, s.nextLabel, "next"))
            compact += index++
        }
        builder.addAction(action(android.R.drawable.ic_menu_close_clear_cancel, s.closeLabel, "stop"))

        return builder
            .setSmallIcon(
                if (s.playing) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause
            )
            .setContentTitle(s.title)
            .setContentText(s.text)
            .setContentIntent(openApp())
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setShowWhen(false)
            .setOngoing(s.playing)
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(media.sessionToken)
                    .setShowActionsInCompactView(*compact.toIntArray())
            )
            .build()
    }

    private fun action(icon: Int, label: String, media: String): Notification.Action =
        Notification.Action.Builder(Icon.createWithResource(this, icon), label, mediaIntent(media))
            .build()

    // Une touche de la notification revient à ce service, qui la renvoie à
    // Flutter. Un code par touche : sans cela, Android confondrait les
    // intentions, qui ne diffèrent que par leur extra.
    private fun mediaIntent(media: String): PendingIntent {
        val intent = Intent(this, BackgroundPlaybackService::class.java)
            .setAction(ACTION_MEDIA)
            .putExtra(EXTRA_MEDIA, media)
        return PendingIntent.getService(
            this,
            media.hashCode(),
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
    }

    // Toucher la notification ramène OMNIA tel qu'on l'a laissé : l'intention
    // du lanceur ne porte aucun fichier, rien ne se rouvre.
    private fun openApp(): PendingIntent? {
        val intent = packageManager.getLaunchIntentForPackage(packageName) ?: return null
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
    }
}
