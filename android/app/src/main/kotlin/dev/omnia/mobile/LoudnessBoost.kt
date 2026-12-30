package dev.omnia.mobile

import android.content.Context
import android.media.AudioManager
import android.media.audiofx.LoudnessEnhancer
import android.util.Log

/// L'amplification au-delà de 100 % : l'effet LoudnessEnhancer d'Android,
/// posé sur la session audio que mpv reçoit (`audiotrack-session-id`).
///
/// Retour du 30 décembre : au-delà de 120-130 %, le son grésillait. La libmpv
/// d'Android n'embarque ni amplificateur ni limiteur de FFmpeg : mpv
/// amplifiait seul, et écrêtait. L'effet du système amplifie, et compresse ce
/// qui dépasserait au lieu de l'écrêter. Côté Flutter : loudness_boost.dart.
object LoudnessBoost {
    private const val TAG = "OMNIA"

    /// Un effet par session : chaque lecteur a la sienne.
    private val effects = HashMap<Int, LoudnessEnhancer>()

    /// Une session audio neuve, ou -1 si le système n'en donne pas.
    fun newSession(context: Context): Int {
        return try {
            val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            manager.generateAudioSessionId()
        } catch (e: Exception) {
            Log.w(TAG, "Session audio refusée", e)
            -1
        }
    }

    /// Règle le gain de [session], en millibels (100 mB = 1 dB) ; 0 coupe
    /// l'effet. Faux si le système le refuse.
    @Synchronized
    fun setGain(session: Int, millibels: Int): Boolean {
        if (session <= 0) return false
        return try {
            val effect = effects.getOrPut(session) { LoudnessEnhancer(session) }
            effect.setTargetGain(millibels.coerceIn(0, 3000))
            effect.setEnabled(millibels > 0)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Amplification refusée", e)
            effects.remove(session)?.let {
                try { it.release() } catch (_: Exception) {}
            }
            false
        }
    }

    /// Libère les effets : l'activité se ferme, et le lecteur avec elle.
    @Synchronized
    fun releaseAll() {
        for (effect in effects.values) {
            try { effect.release() } catch (_: Exception) {}
        }
        effects.clear()
    }
}
