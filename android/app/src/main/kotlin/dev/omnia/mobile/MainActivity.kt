package dev.omnia.mobile

import android.Manifest
import android.app.PictureInPictureParams
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.util.Rational
import android.webkit.MimeTypeMap
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity: FlutterActivity() {
    private val PIP_CHANNEL = "dev.omnia.mobile/pip"
    private val INTENT_CHANNEL = "dev.omnia.mobile/intent"
    private val PERMISSION_CHANNEL = "dev.omnia.mobile/permissions"
    private val UPDATE_CHANNEL = "dev.omnia.mobile/update"
    private val PLAYBACK_CHANNEL = "dev.omnia.mobile/playback"
    private val AUDIO_CHANNEL = "dev.omnia.mobile/audio"

    private var intentMethodChannel: MethodChannel? = null

    /// Résolution du fichier reçu : requêtes au fournisseur, et copie de
    /// secours quand elle est inévitable. Ce sont des appels entre processus,
    /// qui n'ont rien à faire sur le fil principal.
    private val intentWorker = Executors.newSingleThreadExecutor()

    /// Descripteurs et chemins réels, sur leur propre fil : une copie de
    /// secours en cours ne doit pas retenir l'ouverture d'un autre média.
    private val providerWorker = Executors.newSingleThreadExecutor()

    /// L'accueil : liste des ajouts récents et vignettes, sur leurs propres
    /// fils. Ouvrir un fichier ne doit jamais attendre derrière le décodage
    /// d'une image de la liste.
    private val libraryWorker = Executors.newSingleThreadExecutor()
    private val thumbnailWorker = Executors.newFixedThreadPool(2)

    private val mainHandler = Handler(Looper.getMainLooper())

    /// Fichier résolu mais pas encore réclamé par Flutter, au format attendu
    /// par « getInitialFile ». Consommé une seule fois.
    private var pendingFile: Map<String, Any?>? = null

    /// Une résolution est en cours : l'écran d'accueil patiente au lieu de
    /// démarrer à vide puis de sauter sur le fichier.
    @Volatile private var resolving = false

    /// Vrai une fois que le lecteur a posé son écouteur. Avant cela le canal
    /// existe déjà — `configureFlutterEngine` s'exécute pendant `onCreate` —
    /// mais personne ne recevrait l'événement : le résultat est mis de côté.
    private var dartListening = false

    /// Avancement de la copie de secours, de 0 à 1 ; -1 quand rien n'est copié.
    @Volatile private var copyProgress = -1.0

    /// Descripteurs ouverts pour mpv, par numéro. Le lecteur les referme
    /// explicitement en changeant de média : un descripteur oublié reste ouvert
    /// jusqu'à la mort du processus.
    private val openDescriptors = HashMap<Int, ParcelFileDescriptor>()

    /// Extensions audio/vidéo reconnues quand le fournisseur annonce un type
    /// générique (« application/octet-stream »), ce que font plusieurs
    /// messageries pour les fichiers qu'elles ne savent pas classer.
    private val avExtensions = setOf(
        "mp4", "m4v", "mkv", "webm", "avi", "mov", "wmv", "asf", "flv", "ogv",
        "3gp", "divx", "xvid", "mpg", "mpeg", "vob", "ts", "m2ts", "mts", "rm",
        "rmvb", "mp3", "aac", "m4a", "m4b", "flac", "wav", "ogg", "opus", "wma",
        "aiff", "ape", "dts", "ac3", "mka", "mp2", "amr", "spx"
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Rien de lourd ici. La résolution du fichier reçu était faite sur ce
        // fil, copie intégrale comprise : un film d'un gigaoctet et demi
        // bloquait l'affichage du premier écran pendant dix à vingt secondes,
        // et frôlait le « l'application ne répond pas » d'Android.
        startResolvingIntent(intent)
        requestStartupPermissions()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        startResolvingIntent(intent)
    }

    override fun onDestroy() {
        // Descripteurs encore ouverts : ils appartiennent au processus, pas à
        // mpv, et personne d'autre ne les refermerait.
        synchronized(openDescriptors) {
            for (pfd in openDescriptors.values) {
                try { pfd.close() } catch (_: Exception) {}
            }
            openDescriptors.clear()
        }
        LoudnessBoost.releaseAll()
        intentWorker.shutdownNow()
        providerWorker.shutdownNow()
        libraryWorker.shutdownNow()
        thumbnailWorker.shutdownNow()
        // Une fenêtre superposée survit à l'activité qui l'a posée : c'est
        // tout l'intérêt d'un mini-lecteur flottant, et c'est aussi ce qui
        // retenait le processus en vie après la fermeture de l'application.
        // Le son continuait alors derrière une fenêtre que plus rien ne
        // commandait. En la retirant ici, la fermeture redevient une
        // fermeture.
        floatingHandler.removeCallbacks(republishFloating)
        floatingWindow.hide()
        // Même raison pour la notification de lecture : son service garde le
        // processus en vie, et ses touches n'auraient plus personne à qui
        // parler.
        BackgroundPlaybackService.onAction = null
        BackgroundPlaybackService.hide()
        super.onDestroy()
    }

    // Les médias au démarrage : sans eux, OMNIA n'a rien à montrer. La
    // caméra, elle, n'est demandée qu'au moment de scanner un QR code
    // ([withCamera]) : la réclamer au premier lancement surprenait, pour un
    // lecteur vidéo.
    private fun requestStartupPermissions(withCamera: Boolean = false) {
        val permissionsToRequest = mutableListOf<String>()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) { // Android 13+
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_MEDIA_VIDEO) != PackageManager.PERMISSION_GRANTED) {
                permissionsToRequest.add(Manifest.permission.READ_MEDIA_VIDEO)
            }
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_MEDIA_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                permissionsToRequest.add(Manifest.permission.READ_MEDIA_AUDIO)
            }
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED) {
                permissionsToRequest.add(Manifest.permission.READ_MEDIA_IMAGES)
            }
        } else {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                permissionsToRequest.add(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
        }

        if (withCamera &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED
        ) {
            permissionsToRequest.add(Manifest.permission.CAMERA)
        }

        if (permissionsToRequest.isNotEmpty()) {
            ActivityCompat.requestPermissions(this, permissionsToRequest.toTypedArray(), 1001)
        }
    }

    // --- Ouverture depuis une autre application ---------------------------------

    /**
     * Lance la résolution de l'URI reçu sur le fil de fond et rend la main
     * tout de suite. L'interface s'affiche pendant ce temps ; elle réclame le
     * résultat par « getInitialFile », ou le reçoit par « onFileOpened » si
     * l'application tournait déjà.
     */
    private fun startResolvingIntent(intent: Intent?) {
        if (intent == null) return
        val uri = getUriFromIntent(intent) ?: return
        val intentType = intent.type

        val intentFlags = intent.flags
        resolving = true
        copyProgress = -1.0

        intentWorker.execute {
            // La permission de lecture donnée par l'expéditeur ne dure que le
            // temps de la tâche. Rendue durable quand le fournisseur
            // l'autorise, le fichier reste ouvrable depuis les récents.
            takePersistablePermission(intentFlags, uri)
            val outcome = try {
                resolveUri(uri, intentType)
            } catch (e: Throwable) {
                Log.e("OMNIA", "Résolution impossible pour $uri", e)
                null
            }
            mainHandler.post {
                resolving = false
                copyProgress = -1.0
                if (outcome == null) {
                    pendingFile = null
                    return@post
                }
                // Application déjà à l'écran : l'événement suffit, son
                // destinataire est en place. Au démarrage à froid il n'y a
                // encore aucun auditeur, donc on garde le résultat sous la main.
                if (dartListening) {
                    intentMethodChannel?.invokeMethod("onFileOpened", outcome)
                } else {
                    pendingFile = outcome
                }
            }
        }
    }

    private fun takePersistablePermission(intentFlags: Int, uri: Uri) {
        if (uri.scheme != "content") return
        if ((intentFlags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION) == 0) return
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: Exception) {
            // Fournisseur qui ne sait pas rendre la permission durable : la
            // lecture immédiate fonctionne quand même.
        }
    }

    private fun getUriFromIntent(intent: Intent): Uri? {
        if (intent.data != null) return intent.data

        val clipData = intent.clipData
        if (clipData != null && clipData.itemCount > 0) {
            val itemUri = clipData.getItemAt(0)?.uri
            if (itemUri != null) return itemUri
        }

        val extraStream = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }
        if (extraStream != null) return extraStream

        return null
    }

    /**
     * Donne au lecteur de quoi ouvrir l'URI reçu, en évitant toute recopie du
     * média.
     *
     * Dans l'ordre : le vrai chemin physique quand il existe (il permet en plus
     * de lister les fichiers voisins), puis l'URI « content:// » tel quel pour
     * l'audio et la vidéo (mpv le lit par descripteur, sans rien copier), et
     * seulement en dernier recours une copie en cache — réservée aux documents
     * et aux images, dont la taille se compte en mégaoctets.
     *
     * S'exécute sur le fil de fond.
     */
    private fun resolveUri(uri: Uri, intentType: String?): Map<String, Any?>? {
        // 1. Schéma « file » ou chemin nu : rien à demander à un fournisseur.
        val scheme = uri.scheme
        if (scheme == null || scheme == "file") {
            val decodedPath = Uri.decode(uri.path ?: "")
            if (decodedPath.isNotEmpty()) {
                val f = File(decodedPath)
                if (f.exists() && f.canRead()) return resolved(f.absolutePath, f.name)
            }
        }

        val mimeType = try {
            contentResolver.getType(uri) ?: intentType
        } catch (_: Exception) {
            intentType
        }
        val name = fileNameFor(uri, mimeType, intentType)

        // 2. Chemin physique réel derrière un « content:// ». Le meilleur cas :
        // pas de descripteur à gérer, et le panneau peut scanner le dossier.
        val directPath = resolveContentUriToFilePath(uri)
        if (directPath != null) {
            val f = File(directPath)
            if (f.exists() && f.canRead()) {
                Log.i("OMNIA", "Chemin physique résolu : $directPath")
                return resolved(f.absolutePath, f.name)
            }
        }

        // 2a. Le chemin écrit dans l'URI lui-même. C'est le cas d'« Ouvrir
        // avec » depuis un explorateur de fichiers : il partage par son propre
        // fournisseur, que rien ci-dessus ne connaît. Retrouver le chemin réel
        // change tout pour l'utilisateur, car le panneau latéral scanne alors
        // le vrai dossier — exactement comme une ouverture faite depuis
        // l'application. Sans cela, il n'y voyait que le fichier ouvert.
        val size = sizeOf(uri)
        val embeddedPath = pathEmbeddedInUri(uri, name, size)
        if (embeddedPath != null) {
            Log.i("OMNIA", "Chemin lu dans l'URI : $embeddedPath")
            return resolved(embeddedPath, File(embeddedPath).name)
        }

        // 2b. Rien de lisible dans l'URI, mais MediaStore connaît peut-être le
        // même fichier sous son nom. Il ne montre toutefois que les médias :
        // un document n'y figure pas sans l'accès à tous les fichiers.
        val indexedPath = resolveByMediaStoreName(name, size)
        if (indexedPath != null) {
            Log.i("OMNIA", "Chemin retrouvé par MediaStore : $indexedPath")
            return resolved(indexedPath, File(indexedPath).name)
        }

        // 3. Audio ou vidéo derrière un fournisseur qui n'expose pas « _data »
        // (Google Files, Telegram, Drive… le cas courant depuis Android 11) :
        // on rend l'URI, que le lecteur ouvre en descripteur. Zéro octet copié.
        if (isSeekableAvUri(uri, name, mimeType)) {
            return resolved(uri.toString(), name)
        }

        // 4. Dernier recours : copie. Elle a lieu ici, sur le fil de fond, et
        // son avancement est visible à l'écran.
        return copyToCache(uri, name)
    }

    /**
     * Vrai si l'URI désigne un média audio/vidéo que mpv pourra lire ET
     * parcourir par son descripteur.
     *
     * Un descripteur dont la taille est connue vient d'un vrai fichier : mpv
     * peut s'y déplacer. Un fournisseur distant rend un tuyau, de taille -1 :
     * la recherche y serait impossible et la lecture hachée, donc on copie.
     */
    private fun isSeekableAvUri(uri: Uri, name: String, mimeType: String?): Boolean {
        val extension = name.substringAfterLast('.', "").lowercase()
        val isAv = mimeType?.startsWith("video/") == true ||
            mimeType?.startsWith("audio/") == true ||
            avExtensions.contains(extension) ||
            mimeType == "application/octet-stream"
        if (!isAv) return false
        return try {
            contentResolver.openFileDescriptor(uri, "r")?.use { true } ?: false
        } catch (e: Exception) {
            Log.w("OMNIA", "Descripteur refusé pour $uri : ${e.message}")
            false
        }
    }

    /** Nom réel du fichier, extension comprise : c'est lui qui donne le type. */
    private fun fileNameFor(uri: Uri, mimeType: String?, intentType: String?): String {
        var fileName = "fichier_ouvert"
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex != -1) {
                        val name = cursor.getString(nameIndex)
                        if (!name.isNullOrBlank()) fileName = name
                    }
                }
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Nom introuvable pour $uri : ${e.message}")
        }

        val dotIndex = fileName.lastIndexOf('.')
        if (dotIndex != -1 && fileName.length - dotIndex - 1 in 1..5) return fileName

        // Sans extension, le type se déduit du type MIME annoncé.
        var extension = ""
        val type = mimeType ?: intentType
        if (!type.isNullOrBlank()) {
            val mappedExt = MimeTypeMap.getSingleton().getExtensionFromMimeType(type)
            extension = when {
                !mappedExt.isNullOrBlank() -> mappedExt.lowercase()
                type.startsWith("image/") -> type.substringAfter("image/").lowercase().let {
                    if (it == "jpeg") "jpg" else it
                }
                type.startsWith("video/") -> "mp4"
                type.startsWith("audio/") -> "mp3"
                type == "application/pdf" -> "pdf"
                else -> ""
            }
        }
        return if (extension.isEmpty()) fileName else "$fileName.$extension"
    }

    /** Copie en cache, par tampon d'un mégaoctet, avec avancement publié. */
    private fun copyToCache(uri: Uri, name: String): Map<String, Any?>? {
        val cacheFolder = File(cacheDir, "opened_media")
        if (!cacheFolder.exists()) cacheFolder.mkdirs()

        val cleanName = name.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        val outputFile = File(cacheFolder, "${System.currentTimeMillis()}_$cleanName")

        val total = try {
            contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: -1L
        } catch (_: Exception) {
            -1L
        }

        copyProgress = 0.0
        var copied = 0L
        try {
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outputFile).use { output ->
                    val buffer = ByteArray(1024 * 1024)
                    while (true) {
                        val bytesRead = input.read(buffer)
                        if (bytesRead == -1) break
                        output.write(buffer, 0, bytesRead)
                        copied += bytesRead
                        if (total > 0) copyProgress = copied.toDouble() / total
                    }
                }
            }
        } catch (e: Exception) {
            Log.e("OMNIA", "Copie impossible pour $uri", e)
            return null
        } finally {
            copyProgress = -1.0
        }

        if (outputFile.exists() && outputFile.length() > 0) {
            return resolved(outputFile.absolutePath, name)
        }
        return null
    }

    private fun resolved(path: String, name: String): Map<String, Any?> =
        mapOf("status" to "ready", "path" to path, "name" to name)

    private fun resolveContentUriToFilePath(uri: Uri): String? {
        val authority = uri.authority ?: return null

        try {
            // DocumentsContract: ExternalStorageProvider
            if ("com.android.externalstorage.documents" == authority) {
                val docId = DocumentsContract.getDocumentId(uri)
                val split = docId.split(":")
                val type = split[0]
                if ("primary".equals(type, ignoreCase = true)) {
                    val candidate = Environment.getExternalStorageDirectory().path + "/" + split[1]
                    if (File(candidate).exists()) return candidate
                } else {
                    val candidate = "/storage/$type/${split[1]}"
                    if (File(candidate).exists()) return candidate
                }
            }

            // DocumentsContract: MediaDocumentsProvider
            if ("com.android.providers.media.documents" == authority) {
                val docId = DocumentsContract.getDocumentId(uri)
                val split = docId.split(":")
                val type = split[0]
                val id = split[1]
                val contentUri: Uri = when (type) {
                    "image" -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                    "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                    else -> MediaStore.Files.getContentUri("external")
                }
                val selection = "_id=?"
                val selectionArgs = arrayOf(id)
                val path = getDataColumn(contentUri, selection, selectionArgs)
                if (path != null && File(path).exists()) return path
            }

            // Direct MediaStore query
            if ("media" == authority || uri.toString().startsWith("content://media/")) {
                val path = getDataColumn(uri, null, null)
                if (path != null && File(path).exists()) return path
            }

            // DownloadsProvider
            if ("com.android.providers.downloads.documents" == authority) {
                val id = DocumentsContract.getDocumentId(uri)
                if (id.startsWith("raw:")) {
                    val rawPath = id.replaceFirst("raw:", "")
                    if (File(rawPath).exists()) return rawPath
                }
                val contentUri = ContentUris.withAppendedId(
                    Uri.parse("content://downloads/public_downloads"),
                    id.toLongOrNull() ?: 0L
                )
                val path = getDataColumn(contentUri, null, null)
                if (path != null && File(path).exists()) return path
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Chemin physique introuvable pour cet URI : $e")
        }

        return null
    }

    /**
     * Chemin physique lu dans l'URI lui-même.
     *
     * Un explorateur de fichiers partage par son propre fournisseur, et son
     * URI porte presque toujours le chemin : en clair derrière un préfixe de
     * son choix (« /external_files/Download/a.pdf »,
     * « /root/storage/emulated/0/… »), ou encodé dans un seul segment
     * (« file%3A%2F%2F%2Fstorage%2F… »). Aucune convention ne l'impose : on
     * essaie donc chaque suffixe du chemin sous chaque racine de stockage.
     *
     * Ce qui rend le procédé sûr n'est pas la devinette, c'est la
     * vérification : un candidat n'est retenu que s'il existe, se laisse
     * lire, porte le même nom et fait la même taille que ce que le
     * fournisseur annonce. Substituer un chemin à l'URI reçu décide de ce qui
     * sera lu — un homonyme d'un autre dossier ne doit jamais passer.
     */
    private fun pathEmbeddedInUri(uri: Uri, name: String, size: Long): String? {
        if (uri.scheme != "content") return null
        val roots = storageRoots()
        val candidates = LinkedHashSet<String>()

        fun consider(text: String) {
            val clean = text.removePrefix("file://")
            // Un chemin absolu déjà complet, quel que soit le préfixe devant.
            val absolute = clean.indexOf("/storage/")
            if (absolute >= 0) candidates.add(clean.substring(absolute))
            val legacy = clean.indexOf("/sdcard/")
            if (legacy >= 0 && roots.isNotEmpty()) {
                candidates.add(roots.first() + clean.substring(legacy + "/sdcard".length))
            }
            // Chaque suffixe, sous chaque racine : le préfixe du fournisseur
            // est un nom qu'il s'est choisi, pas un dossier.
            val parts = clean.split('/').filter { it.isNotEmpty() }
            for (start in parts.indices) {
                val suffix = parts.subList(start, parts.size).joinToString("/")
                for (root in roots) candidates.add("$root/$suffix")
            }
        }

        try {
            // « path » est déjà décodé ; un segment peut encore porter un
            // chemin entier, encodé une seconde fois.
            uri.path?.let { consider(it) }
            for (segment in uri.pathSegments) {
                if (segment.contains('/')) consider(segment)
                val decoded = Uri.decode(segment)
                if (decoded != segment) consider(decoded)
            }

            for (candidate in candidates) {
                val file = File(candidate)
                if (!file.isFile || !file.canRead()) continue
                if (name.isNotBlank() && file.name != name) continue
                if (size > 0 && file.length() != size) continue
                return file.absolutePath
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Lecture du chemin dans l'URI impossible : $e")
        }
        return null
    }

    /**
     * Les volumes de stockage montés : chemin, nom donné par le système
     * (« Carte SD SanDisk »), amovible ou non.
     *
     * Lister « /storage » ne suffit plus : depuis Android 11, une application
     * n'a pas le droit d'y lire la liste des volumes, et la carte mémoire
     * manquait à l'onglet Dossiers. Le gestionnaire de stockage les connaît
     * tous. Avant Android 11, il ne donne pas leur chemin ; une carte est
     * alors montée sous « /storage/<son identifiant> ».
     */
    private fun storageVolumes(): List<Map<String, Any>> {
        val volumes = ArrayList<Map<String, Any>>()
        val seen = HashSet<String>()
        try {
            val manager = getSystemService(Context.STORAGE_SERVICE) as StorageManager
            for (volume in manager.storageVolumes) {
                val state = volume.state
                if (state != Environment.MEDIA_MOUNTED && state != Environment.MEDIA_MOUNTED_READ_ONLY) continue
                val path = when {
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.R -> volume.directory?.path
                    volume.isPrimary -> Environment.getExternalStorageDirectory().path
                    else -> volume.uuid?.let { "/storage/$it" }
                } ?: continue
                if (!seen.add(path)) continue
                volumes.add(
                    mapOf(
                        "path" to path,
                        "label" to (volume.getDescription(this) ?: ""),
                        "removable" to volume.isRemovable,
                    ),
                )
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Liste des volumes de stockage indisponible : $e")
        }
        // Retour du 18 décembre : la mémoire interne apparaissait, pas la carte
        // SD. Certains téléphones ne la rapportent pas par StorageManager.
        // Chaque volume externe a pourtant un dossier propre à l'application
        // (« <volume>/Android/data/<paquet>/files »), qu'Android donne sans
        // permission : sa racine est celle du volume.
        try {
            val primary = Environment.getExternalStorageDirectory().path
            for (dir in getExternalFilesDirs(null)) {
                val path = dir?.path ?: continue
                val marker = path.indexOf("/Android/data/")
                if (marker <= 0) continue
                val root = path.substring(0, marker)
                if (root == primary || !seen.add(root)) continue
                volumes.add(mapOf("path" to root, "label" to "", "removable" to true))
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Dossiers externes de l'application indisponibles : $e")
        }
        // Et les volumes que le magasin de médias connaît (Android 10 et plus) :
        // leur nom est celui du dossier sous « /storage ».
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                for (name in MediaStore.getExternalVolumeNames(this)) {
                    if (name == MediaStore.VOLUME_EXTERNAL_PRIMARY) continue
                    val candidates = listOf(name, name.uppercase())
                    for (candidate in candidates) {
                        val root = File("/storage", candidate)
                        if (root.isDirectory && seen.add(root.path)) {
                            volumes.add(mapOf("path" to root.path, "label" to "", "removable" to true))
                            break
                        }
                    }
                }
            } catch (e: Exception) {
                Log.w("OMNIA", "Volumes du magasin de médias indisponibles : $e")
            }
        }
        return volumes
    }

    /// Racines de stockage où chercher : la mémoire interne d'abord, puis les
    /// cartes et clés montées — celles que le système connaît, puis celles
    /// qu'on trouve sous « /storage ».
    private fun storageRoots(): List<String> {
        val roots = LinkedHashSet<String>()
        roots.add(Environment.getExternalStorageDirectory().path)
        storageVolumes().forEach { volume -> (volume["path"] as? String)?.let { roots.add(it) } }
        try {
            File("/storage").listFiles()?.forEach { volume ->
                if (volume.isDirectory && volume.name != "emulated" && volume.name != "self") {
                    roots.add(volume.path)
                }
            }
        } catch (_: Exception) {
            // Liste des volumes refusée : la mémoire interne suffit.
        }
        return roots.toList()
    }

    private fun getDataColumn(uri: Uri, selection: String?, selectionArgs: Array<String>?): String? {
        val column = "_data"
        val projection = arrayOf(column)
        try {
            contentResolver.query(uri, projection, selection, selectionArgs, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val columnIndex = cursor.getColumnIndex(column)
                    if (columnIndex != -1) {
                        return cursor.getString(columnIndex)
                    }
                }
            }
        } catch (_: Exception) {}
        return null
    }

    private fun resolveRealStoragePath(cachedPath: String): String {
        try {
            val file = File(cachedPath)
            if (!cachedPath.contains("/cache/")) return cachedPath

            val fileName = file.name
            val projection = arrayOf(MediaStore.MediaColumns.DATA)
            val selection = "${MediaStore.MediaColumns.DISPLAY_NAME} = ?"
            val selectionArgs = arrayOf(fileName)

            val uris = arrayOf(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                MediaStore.Files.getContentUri("external")
            )

            for (contentUri in uris) {
                contentResolver.query(contentUri, projection, selection, selectionArgs, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val realPath = cursor.getString(0)
                        if (!realPath.isNullOrBlank() && File(realPath).exists()) {
                            return realPath
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w("OMNIA", "Chemin réel introuvable pour $cachedPath", e)
        }
        return cachedPath
    }

    // --- Voisins d'un média partagé ---------------------------------------------

    /// Au-delà, la liste cesse d'être utile et son passage par le canal de la
    /// plateforme coûterait cher : un « bucket » comme Téléchargements compte
    /// facilement des dizaines de milliers de lignes.
    private val maxSiblings = 2000

    /// Colonnes qu'une ligne de MediaStore doit toujours rendre : sans elles,
    /// il n'y a ni entrée à afficher ni fichier à ouvrir.
    private val mediaColumnsCore = arrayOf(
        MediaStore.MediaColumns._ID,
        MediaStore.MediaColumns.DISPLAY_NAME,
        MediaStore.MediaColumns.SIZE,
        MediaStore.MediaColumns.DATE_MODIFIED,
        "_data"
    )

    /// Projections tentées dans l'ordre, de la plus riche à la plus sobre.
    ///
    /// Une seule colonne inconnue fait échouer la requête entière, et toutes
    /// les versions d'Android n'exposent pas les mêmes colonnes sur la table
    /// des fichiers. Les renoncer une par une plutôt qu'en bloc : perdre le
    /// nom du dossier ou la nature du média coûte un repli, pas la liste.
    private val mediaProjections = arrayOf(
        mediaColumnsCore + arrayOf(
            MediaStore.Files.FileColumns.MEDIA_TYPE,
            "bucket_id",
            "bucket_display_name"
        ),
        mediaColumnsCore + arrayOf("bucket_id", "bucket_display_name"),
        mediaColumnsCore
    )

    /// Une ligne de MediaStore, réduite à ce dont le panneau a besoin.
    private class MediaRow(
        val id: Long,
        val name: String?,
        val size: Long,
        val modified: Long,
        val mediaType: Int,
        val bucketId: String?,
        val bucketName: String?,
        val data: String?
    )

    /// Taille annoncée par le fournisseur, ou -1. Elle lève l'ambiguïté entre
    /// deux fichiers de même nom rangés dans deux dossiers différents.
    ///
    /// Une seule requête, et aucun descripteur ouvert : cette mesure est prise
    /// pendant la résolution du fichier reçu, le moment où l'utilisateur
    /// attend l'image.
    private fun sizeOf(uri: Uri): Long {
        if (uri.scheme != "content") return -1L
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val i = c.getColumnIndex(OpenableColumns.SIZE)
                    if (i != -1 && !c.isNull(i)) return c.getLong(i)
                }
            }
        } catch (_: Exception) {
            // Fournisseur sans cette colonne : la taille restera inconnue.
        }
        return -1L
    }

    /// Lignes correspondant à la requête, avec repli sur les projections plus
    /// sobres.
    ///
    /// Ne lève jamais : sans permission de lecture des médias, MediaStore
    /// refuse la requête par une `SecurityException`, et lister les voisins
    /// n'est qu'un supplément — le fichier demandé, lui, s'ouvre quand même.
    private fun queryRows(
        uri: Uri,
        selection: String?,
        args: Array<String>?,
        limit: Int = maxSiblings
    ): List<MediaRow> {
        for (projection in mediaProjections) {
            try {
                contentResolver.query(
                    uri,
                    projection,
                    selection,
                    args,
                    // Trié par nom : une liste écourtée reste cohérente, et le
                    // panneau n'a plus qu'à affiner avec son propre tri.
                    "${MediaStore.MediaColumns.DISPLAY_NAME} ASC"
                )?.use { c ->
                    val rows = mutableListOf<MediaRow>()
                    val idIndex = c.getColumnIndex(MediaStore.MediaColumns._ID)
                    val nameIndex = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                    val sizeIndex = c.getColumnIndex(MediaStore.MediaColumns.SIZE)
                    val dateIndex = c.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
                    val typeIndex = c.getColumnIndex(MediaStore.Files.FileColumns.MEDIA_TYPE)
                    val bucketIndex = c.getColumnIndex("bucket_id")
                    val bucketNameIndex = c.getColumnIndex("bucket_display_name")
                    val dataIndex = c.getColumnIndex("_data")
                    while (c.moveToNext() && rows.size < limit) {
                        rows.add(
                            MediaRow(
                                id = if (idIndex != -1) c.getLong(idIndex) else -1L,
                                name = if (nameIndex != -1) c.getString(nameIndex) else null,
                                size = if (sizeIndex != -1 && !c.isNull(sizeIndex)) c.getLong(sizeIndex) else -1L,
                                modified = if (dateIndex != -1 && !c.isNull(dateIndex)) c.getLong(dateIndex) else -1L,
                                mediaType = if (typeIndex != -1 && !c.isNull(typeIndex)) c.getInt(typeIndex) else 0,
                                bucketId = if (bucketIndex != -1) c.getString(bucketIndex) else null,
                                bucketName = if (bucketNameIndex != -1) c.getString(bucketNameIndex) else null,
                                data = if (dataIndex != -1) c.getString(dataIndex) else null
                            )
                        )
                    }
                    return rows
                }
            } catch (e: Exception) {
                Log.w("OMNIA", "Requête MediaStore refusée sur $uri : ${e.message}")
            }
        }
        return emptyList()
    }

    /**
     * Par quoi ouvrir ce voisin : son chemin physique dès qu'il est vraiment
     * lisible, sinon son URI MediaStore.
     *
     * L'URI est bâti sur la collection correspondant à la nature du média, pas
     * sur la collection « fichiers ». Depuis Android 13 la permission est
     * accordée par nature (READ_MEDIA_VIDEO, _AUDIO, _IMAGES) : le même média
     * désigné par « …/external/file/42 » se voit refuser son descripteur, là
     * où « …/external/video/media/42 » s'ouvre sans histoire.
     */
    private fun sourceFor(row: MediaRow): String {
        val data = row.data
        if (data != null && File(data).canRead()) return data
        val collection = when (row.mediaType) {
            MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO ->
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            MediaStore.Files.FileColumns.MEDIA_TYPE_AUDIO ->
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE ->
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Files.getContentUri("external")
        }
        return ContentUris.withAppendedId(collection, row.id).toString()
    }

    /**
     * Ligne MediaStore d'un fichier retrouvé par son nom.
     *
     * Sans la taille, deux homonymes rangés dans deux dossiers ne se
     * distinguent pas : on n'accepte alors qu'un résultat unique. Ouvrir le
     * voisin d'un autre dossier serait pire que de ne rien lister.
     */
    private fun rowByName(name: String, size: Long): MediaRow? {
        if (name.isBlank()) return null
        val files = MediaStore.Files.getContentUri("external")
        // Quelques lignes suffisent : on cherche une correspondance franche, pas
        // un inventaire. Un nom banal (« video.mp4 ») en aurait des centaines.
        val fewRows = 8
        if (size > 0) {
            val exact = queryRows(
                files,
                "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.SIZE}=?",
                arrayOf(name, size.toString()),
                fewRows
            )
            exact.firstOrNull { it.data != null }?.let { return it }
            exact.firstOrNull()?.let { return it }
        }
        val byName = queryRows(
            files,
            "${MediaStore.MediaColumns.DISPLAY_NAME}=?",
            arrayOf(name),
            fewRows
        )
        return if (byName.size == 1) byName.first() else null
    }

    /// Chemin physique d'un fichier indexé sous ce nom, s'il est vraiment
    /// lisible. Dernier recours de la résolution d'un URI reçu.
    ///
    /// Sans la taille, on s'abstient : substituer un chemin à l'URI reçu décide
    /// de ce qui sera lu, et un homonyme ferait lire à l'utilisateur un tout
    /// autre fichier que celui qu'il a désigné. Lister des voisins d'après un
    /// nom seul est un pari acceptable ; ouvrir, non.
    private fun resolveByMediaStoreName(name: String, size: Long): String? {
        if (size <= 0) return null
        val data = rowByName(name, size)?.data ?: return null
        val f = File(data)
        return if (f.exists() && f.canRead()) data else null
    }

    /**
     * Liste les fichiers voisins d'un média partagé.
     *
     * Un URI reçu d'« Ouvrir avec » n'a pas de dossier parent dans le système
     * de fichiers : on ne peut pas le scanner. MediaStore, lui, connaît le
     * « bucket » (le dossier) de chaque média indexé : on renvoie ses voisins
     * pour que le panneau latéral les affiche, comme le fait un scan de dossier
     * pour un chemin réel.
     *
     * [source] est l'URI partagé, ou le chemin de la copie en cache quand il a
     * fallu recopier le fichier : dans ce cas le dossier de la copie ne
     * contient que lui, et ce sont encore les voisins de l'original qu'il faut.
     * [displayName] est le nom réel déjà relevé par le lecteur ; sans lui, on
     * le redemande au fournisseur.
     *
     * Rien n'est filtré par type : c'est Dart qui tranche ce qu'OMNIA sait
     * lire, d'après le seul nom du fichier. Une seule définition des types
     * pris en charge, celle de MediaRouter.
     *
     * La réponse porte « self », le chemin sous lequel le fichier déjà ouvert
     * figure dans la liste. Reconnaître sa ligne demande les identifiants de
     * MediaStore, qui ne sortent pas d'ici ; en décider la conséquence — garder
     * le chemin par lequel le lecteur connaît ce fichier — revient à Dart, qui
     * se teste sans Android.
     *
     * S'exécute sur le fil de fond.
     */
    private fun listSiblings(source: String, displayName: String?): Map<String, Any?> {
        val empty = mapOf(
            "folder" to null,
            "self" to null,
            "files" to emptyList<Map<String, Any?>>()
        )
        if (source.isEmpty()) return empty
        val uri = try { Uri.parse(source) } catch (_: Exception) { return empty }
        val isContent = uri.scheme == "content"

        val name = if (!displayName.isNullOrBlank()) {
            displayName
        } else if (isContent) {
            fileNameFor(uri, null, null)
        } else {
            File(source).name
        }
        // Un chemin nu n'a rien à demander au fournisseur ; et « Uri.parse »
        // amputerait un nom contenant « ? » ou « # », d'où la lecture directe.
        val size = if (isContent) sizeOf(uri) else File(source).let {
            if (it.isFile) it.length() else -1L
        }

        // Un URI de MediaStore se lit directement ; tout le reste — fournisseur
        // de documents, fournisseur d'une autre application, copie en cache —
        // se retrouve par le nom du fichier.
        val row = (if (uri.authority == "media") {
            queryRows(uri, null, null, 1).firstOrNull()
        } else {
            null
        }) ?: rowByName(name, size) ?: return empty

        val parent = row.data?.substringBeforeLast('/', "")?.takeIf { it.isNotEmpty() }

        // Le dossier lui-même, quand il se laisse lire : c'est la liste
        // exacte, documents compris. MediaStore ne montre que les médias à une
        // application ordinaire — un PDF ouvert de l'extérieur n'y avait donc
        // jamais de voisins, quel que soit le contenu de son dossier.
        if (parent != null) {
            val listed = listDirectory(File(parent))
            if (listed != null) {
                return mapOf("folder" to parent, "self" to row.data, "files" to listed)
            }
        }

        val bucket = row.bucketId
        // Par quoi désigner le dossier dans la requête : sa colonne quand la
        // table la connaît, sinon le chemin physique — et le second motif
        // écarte alors les sous-dossiers.
        val query: Pair<String, Array<String>> = when {
            bucket != null -> "bucket_id=?" to arrayOf(bucket)
            parent != null -> "_data LIKE ? AND _data NOT LIKE ?" to
                arrayOf("$parent/%", "$parent/%/%")
            // Fournisseur distant (Drive, messagerie) : le fichier n'est indexé
            // nulle part, il n'a pas de dossier à montrer.
            else -> return empty
        }

        val rows = queryRows(
            MediaStore.Files.getContentUri("external"),
            query.first,
            query.second
        )
        if (rows.isEmpty()) return empty

        var self: String? = null
        val files = mutableListOf<Map<String, Any?>>()
        for (sibling in rows) {
            val siblingName = sibling.name ?: continue
            val path = sourceFor(sibling)
            // La ligne du fichier déjà ouvert. L'identifiant tranche ; le nom
            // et la taille rattrapent le cas où la ligne de départ vient d'une
            // autre collection que celle qui vient d'être parcourue.
            if (self == null &&
                (sibling.id == row.id ||
                    (siblingName == name && size > 0 && sibling.size == size))
            ) {
                self = path
            }
            files.add(
                mapOf(
                    "name" to siblingName,
                    "path" to path,
                    // Colonnes absentes : « null » plutôt que zéro, sinon le
                    // panneau trierait par date et par taille des fichiers
                    // vides datés de 1970.
                    "size" to (if (sibling.size > 0) sibling.size else null),
                    // MediaStore date en secondes, Dart en millisecondes.
                    "modified" to
                        (if (sibling.modified > 0) sibling.modified * 1000 else null)
                )
            )
        }

        return mapOf(
            "folder" to (parent ?: row.bucketName),
            "self" to self,
            "files" to files
        )
    }

    /// Les fichiers d'un dossier, lus dans le système de fichiers.
    ///
    /// `null` quand le dossier ne se laisse pas lire ou ne contient rien :
    /// l'appelant retombe alors sur MediaStore. Les fichiers cachés restent
    /// cachés, et rien n'est filtré par type — c'est Dart qui tranche ce
    /// qu'OMNIA sait lire.
    private fun listDirectory(dir: File): List<Map<String, Any?>>? {
        val entries = try {
            dir.listFiles()
        } catch (_: Exception) {
            null
        } ?: return null
        val files = entries
            .filter { it.isFile && !it.isHidden }
            .sortedBy { it.name.lowercase() }
            .take(maxSiblings)
        if (files.isEmpty()) return null
        return files.map { file ->
            mapOf(
                "name" to file.name,
                "path" to file.absolutePath,
                // Zéro vaut « inconnu » : le panneau ne doit pas trier des
                // fichiers vides datés de 1970.
                "size" to (if (file.length() > 0) file.length() else null),
                // Déjà en millisecondes, contrairement à MediaStore.
                "modified" to (if (file.lastModified() > 0) file.lastModified() else null)
            )
        }
    }

    // --- Accueil : ajouts récents et vignettes ----------------------------------

    /**
     * Fichiers récemment ajoutés au téléphone, du plus récent au plus ancien.
     *
     * Rien n'est filtré par type ici : c'est Dart qui tranche ce qu'OMNIA sait
     * lire, d'après le nom du fichier — une seule définition des types pris en
     * charge. Les fichiers illisibles sont écartés, eux : les montrer serait
     * promettre une ouverture qui échouera.
     *
     * MediaStore ne montre à une application que ce qu'elle a le droit de
     * lire : les médias avec les autorisations ordinaires, les documents en
     * plus avec l'accès à tous les fichiers.
     *
     * S'exécute sur le fil de la bibliothèque.
     */
    private fun recentlyAdded(limit: Int): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        val projection = arrayOf(
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_ADDED,
            MediaStore.MediaColumns.DATE_MODIFIED,
            "_data"
        )
        try {
            contentResolver.query(
                MediaStore.Files.getContentUri("external"),
                projection,
                // Les dossiers n'ont pas de type ; les fichiers vides n'ont rien
                // à montrer.
                "${MediaStore.MediaColumns.MIME_TYPE} IS NOT NULL AND " +
                    "${MediaStore.MediaColumns.SIZE} > 0",
                null,
                "${MediaStore.MediaColumns.DATE_ADDED} DESC"
            )?.use { c ->
                val nameIndex = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                val sizeIndex = c.getColumnIndex(MediaStore.MediaColumns.SIZE)
                val addedIndex = c.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED)
                val modifiedIndex = c.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
                val dataIndex = c.getColumnIndex("_data")
                if (dataIndex == -1) return rows
                while (c.moveToNext() && rows.size < limit) {
                    val data = c.getString(dataIndex) ?: continue
                    val file = File(data)
                    if (!file.isFile || !file.canRead()) continue
                    rows.add(
                        mapOf(
                            "path" to data,
                            "name" to ((if (nameIndex != -1) c.getString(nameIndex) else null)
                                ?: file.name),
                            "size" to (if (sizeIndex != -1 && !c.isNull(sizeIndex)) c.getLong(sizeIndex) else null),
                            // MediaStore date en secondes, Dart en millisecondes.
                            "added" to (if (addedIndex != -1 && !c.isNull(addedIndex)) c.getLong(addedIndex) * 1000 else null),
                            "modified" to (if (modifiedIndex != -1 && !c.isNull(modifiedIndex)) c.getLong(modifiedIndex) * 1000 else null)
                        )
                    )
                }
            }
        } catch (e: Exception) {
            // Autorisation refusée : l'accueil montrera une liste vide et dira
            // pourquoi, plutôt que de planter.
            Log.w("OMNIA", "Ajouts récents illisibles : ${e.message}")
        }
        return rows
    }

    /**
     * Vignette d'un fichier, en JPEG, de [size] pixels au plus de côté.
     *
     * [kind] vient de Dart, qui seul connaît les types d'OMNIA : « video »,
     * « audio », « image » ou « pdf ». `null` quand il n'y a rien à montrer —
     * une musique sans pochette, un fichier abîmé — et l'accueil pose alors
     * l'icône du type.
     *
     * S'exécute sur le fil des vignettes.
     */
    private fun thumbnail(path: String, kind: String, size: Int): ByteArray? {
        if (path.isEmpty() || size <= 0) return null
        val bitmap = try {
            when (kind) {
                "video" -> videoFrame(path, size)
                "audio" -> audioCover(path, size)
                "image" -> scaledImage(path, size)
                "pdf" -> pdfFirstPage(path, size)
                else -> null
            }
        } catch (e: Throwable) {
            // Fichier abîmé, protégé, ou format que le système ne sait pas
            // décoder : pas de vignette, et c'est tout.
            Log.w("OMNIA", "Vignette impossible pour $path : $e")
            null
        } ?: return null
        return try {
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 82, out)
            out.toByteArray()
        } catch (e: Throwable) {
            null
        } finally {
            bitmap.recycle()
        }
    }

    private fun retrieverFor(path: String): MediaMetadataRetriever {
        val retriever = MediaMetadataRetriever()
        if (path.startsWith("content://")) {
            retriever.setDataSource(this, Uri.parse(path))
        } else {
            retriever.setDataSource(path)
        }
        return retriever
    }

    private fun releaseQuietly(retriever: MediaMetadataRetriever) {
        try {
            retriever.release()
        } catch (_: Exception) {
            // Déjà libéré : rien à faire.
        }
    }

    /// Une image de la vidéo, prise un peu après le début : la toute première
    /// est souvent noire, le temps d'un fondu d'ouverture.
    private fun videoFrame(path: String, size: Int): Bitmap? {
        val retriever = retrieverFor(path)
        try {
            val at = 2_000_000L
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                // Réduite par le décodeur lui-même : une image 4K entière pèse
                // plus de trente mégaoctets, de quoi faire tomber un téléphone
                // modeste à court de mémoire.
                return retriever.getScaledFrameAtTime(
                    at,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                    size,
                    size
                )
            }
            val frame = retriever.getFrameAtTime(at, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
            return fit(frame, size)
        } finally {
            releaseQuietly(retriever)
        }
    }

    private fun audioCover(path: String, size: Int): Bitmap? {
        val retriever = retrieverFor(path)
        try {
            val picture = retriever.embeddedPicture ?: return null
            return decodeSampled(size) { options ->
                BitmapFactory.decodeByteArray(picture, 0, picture.size, options)
            }
        } finally {
            releaseQuietly(retriever)
        }
    }

    private fun scaledImage(path: String, size: Int): Bitmap? {
        if (path.startsWith("content://")) {
            val uri = Uri.parse(path)
            return decodeSampled(size) { options ->
                contentResolver.openInputStream(uri)?.use {
                    BitmapFactory.decodeStream(it, null, options)
                }
            }
        }
        return decodeSampled(size) { options -> BitmapFactory.decodeFile(path, options) }
    }

    /// Décode en deux temps : les dimensions d'abord, puis l'image réduite par
    /// puissances de deux. Décoder une photo de 48 mégapixels en entier pour
    /// en tirer une vignette ferait tomber un téléphone modeste à court de
    /// mémoire.
    private fun decodeSampled(size: Int, decode: (BitmapFactory.Options) -> Bitmap?): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        decode(bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= size) {
            sample *= 2
        }
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val bitmap = decode(options) ?: return null
        return fit(bitmap, size)
    }

    /// Ramène [source] à [size] pixels au plus de côté, proportions gardées.
    private fun fit(source: Bitmap, size: Int): Bitmap {
        val longest = maxOf(source.width, source.height)
        if (longest <= size) return source
        val scale = size.toFloat() / longest
        val scaled = Bitmap.createScaledBitmap(
            source,
            maxOf(1, (source.width * scale).toInt()),
            maxOf(1, (source.height * scale).toInt()),
            true
        )
        if (scaled != source) source.recycle()
        return scaled
    }

    /// La première page d'un PDF, par le moteur d'Android : pas besoin de
    /// charger celui de l'application pour une vignette.
    private fun pdfFirstPage(path: String, size: Int): Bitmap? {
        val descriptor = if (path.startsWith("content://")) {
            contentResolver.openFileDescriptor(Uri.parse(path), "r")
        } else {
            ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
        } ?: return null
        try {
            val renderer = PdfRenderer(descriptor)
            try {
                if (renderer.pageCount == 0) return null
                val page = renderer.openPage(0)
                try {
                    val scale = size.toFloat() / maxOf(page.width, page.height)
                    val width = maxOf(1, (page.width * scale).toInt())
                    val height = maxOf(1, (page.height * scale).toInt())
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    // Le papier : une page rendue sur fond transparent devient
                    // noire une fois compressée en JPEG.
                    bitmap.eraseColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    return bitmap
                } finally {
                    page.close()
                }
            } finally {
                renderer.close()
            }
        } finally {
            try {
                descriptor.close()
            } catch (_: Exception) {
                // Déjà fermé par le moteur : rien à faire.
            }
        }
    }

    // --- Descripteurs de fichier pour mpv ---------------------------------------

    /**
     * Ouvre un descripteur en lecture sur un URI « content:// » et rend son
     * numéro, que le lecteur passe à mpv sous la forme « fd://<n> ».
     *
     * Le [ParcelFileDescriptor] est conservé ici : c'est lui le propriétaire.
     * mpv ne referme pas les descripteurs de « fd:// » — seul
     * « closeDescriptor » le fait, une fois et une seule.
     */
    private fun openDescriptor(uriText: String): Int {
        return try {
            val pfd = contentResolver.openFileDescriptor(Uri.parse(uriText), "r") ?: return -1
            val fd = pfd.fd
            synchronized(openDescriptors) { openDescriptors[fd] = pfd }
            fd
        } catch (e: Exception) {
            Log.w("OMNIA", "Descripteur impossible pour $uriText : ${e.message}")
            -1
        }
    }

    // La session de lecture telle que Flutter l'envoie, textes traduits
    // compris : Android ne parle pas la langue choisie dans OMNIA.
    private fun playbackSession(call: MethodCall): BackgroundPlaybackService.Session =
        BackgroundPlaybackService.Session(
            title = call.argument<String>("title") ?: "OMNIA",
            text = call.argument<String>("text") ?: "",
            playing = call.argument<Boolean>("playing") ?: false,
            positionMs = (call.argument<Number>("positionMs") ?: 0).toLong(),
            durationMs = (call.argument<Number>("durationMs") ?: 0).toLong(),
            speed = (call.argument<Number>("speed") ?: 1.0).toFloat(),
            canSkip = call.argument<Boolean>("canSkip") ?: false,
            channelName = call.argument<String>("channel") ?: "OMNIA",
            playLabel = call.argument<String>("play") ?: "Play",
            pauseLabel = call.argument<String>("pause") ?: "Pause",
            previousLabel = call.argument<String>("previous") ?: "Previous",
            nextLabel = call.argument<String>("next") ?: "Next",
            closeLabel = call.argument<String>("close") ?: "Close"
        )

    private fun closeDescriptor(fd: Int): Boolean {
        val pfd = synchronized(openDescriptors) { openDescriptors.remove(fd) } ?: return false
        return try {
            pfd.close()
            true
        } catch (e: Exception) {
            Log.w("OMNIA", "Fermeture du descripteur $fd impossible : ${e.message}")
            false
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Configuration PiP
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PIP_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enterPip" -> {
                    val width = call.argument<Int>("aspectRatioWidth") ?: 16
                    val height = call.argument<Int>("aspectRatioHeight") ?: 9
                    val success = enterPipMode(width, height)
                    result.success(success)
                }
                "openPipSettings" -> {
                    result.success(openPipSettings())
                }
                "isPipSupported" -> {
                    result.success(pipSupported())
                }
                "windowCapabilities" -> {
                    result.success(
                        mapOf(
                            "pip" to pipSupported(),
                            "overlay" to Settings.canDrawOverlays(this)
                        )
                    )
                }
                "requestOverlayPermission" -> {
                    result.success(requestOverlayPermission())
                }
                "screenCaptureSupported" -> {
                    result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP)
                }
                "startScreenCapture" -> {
                    startScreenCapture(result)
                }
                "stopScreenCapture" -> {
                    ScreenCaptureService.stop(this)
                    result.success(true)
                }
                "showFloating" -> {
                    val w = call.argument<Int>("width") ?: 480
                    val h = call.argument<Int>("height") ?: 270
                    val mode = call.argument<String>("mode")
                        ?: FloatingPlayerWindow.MODE_VIDEO
                    val scrollable = call.argument<Boolean>("scrollable") ?: false
                    result.success(showFloating(w, h, mode, scrollable))
                }
                "setFloatingImagePath" -> {
                    val path = call.argument<String>("path") ?: ""
                    result.success(floatingWindow.setImagePath(path))
                }
                "setFloatingImageBytes" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    result.success(
                        if (bytes == null) false else floatingWindow.setImageBytes(bytes)
                    )
                }
                "setFloatingProgress" -> {
                    val f = call.argument<Double>("fraction") ?: -1.0
                    floatingWindow.setProgress(f)
                    result.success(true)
                }
                "setFloatingText" -> {
                    result.success(
                        floatingWindow.setText(call.argument<String>("text") ?: "")
                    )
                }
                "setFloatingLabel" -> {
                    floatingWindow.setLabel(call.argument<String>("text") ?: "")
                    result.success(true)
                }
                "hideFloating" -> {
                    floatingWid = 0L
                    floatingWindow.hide()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // Lecture écran verrouillé : la notification, l'écran verrouillé et
        // les touches d'un casque. Flutter dit quoi montrer ; les touches lui
        // reviennent, et passent par son bus de commandes.
        val playbackChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLAYBACK_CHANNEL)
        BackgroundPlaybackService.onAction = { media, position ->
            mainHandler.post {
                playbackChannel.invokeMethod(
                    "onMediaAction",
                    mapOf("action" to media, "positionMs" to position)
                )
            }
        }
        playbackChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> result.success(BackgroundPlaybackService.show(this, playbackSession(call)))
                "hide" -> {
                    BackgroundPlaybackService.hide()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // Amplification au-delà de 100 % : la session audio de mpv et l'effet
        // du système posé dessus (LoudnessBoost.kt).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "newSession" -> result.success(LoudnessBoost.newSession(this))
                "setGain" -> result.success(
                    LoudnessBoost.setGain(
                        call.argument<Int>("session") ?: -1,
                        call.argument<Int>("millibels") ?: 0
                    )
                )
                else -> result.notImplemented()
            }
        }

        // Configuration Intent « Ouvrir avec », chemins réels et descripteurs
        intentMethodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, INTENT_CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "beginListening" -> {
                        dartListening = true
                        result.success(true)
                    }
                    "getInitialFile" -> {
                        val ready = pendingFile
                        when {
                            // Consommé une seule fois : l'écran d'accueil et le
                            // lecteur le réclament tous les deux.
                            ready != null -> {
                                pendingFile = null
                                result.success(ready)
                            }
                            resolving -> result.success(
                                mapOf("status" to "pending", "progress" to copyProgress)
                            )
                            else -> result.success(null)
                        }
                    }
                    "resolveRealStoragePath" -> {
                        val path = call.argument<String>("path") ?: ""
                        // Requêtes MediaStore : hors du fil principal.
                        providerWorker.execute {
                            val resolvedPath = resolveRealStoragePath(path)
                            mainHandler.post { result.success(resolvedPath) }
                        }
                    }
                    "openDescriptor" -> {
                        val uriText = call.argument<String>("uri") ?: ""
                        providerWorker.execute {
                            val fd = openDescriptor(uriText)
                            mainHandler.post { result.success(fd) }
                        }
                    }
                    "closeDescriptor" -> {
                        val fd = call.argument<Int>("fd") ?: -1
                        result.success(closeDescriptor(fd))
                    }
                    "listSiblings" -> {
                        val uriText = call.argument<String>("uri") ?: ""
                        val name = call.argument<String>("name")
                        // Requêtes MediaStore : hors du fil principal.
                        providerWorker.execute {
                            val siblings = listSiblings(uriText, name)
                            mainHandler.post { result.success(siblings) }
                        }
                    }
                    "recentlyAdded" -> {
                        val limit = call.argument<Int>("limit") ?: 200
                        libraryWorker.execute {
                            val rows = recentlyAdded(limit)
                            mainHandler.post { result.success(rows) }
                        }
                    }
                    "thumbnail" -> {
                        val path = call.argument<String>("path") ?: ""
                        val kind = call.argument<String>("kind") ?: ""
                        val size = call.argument<Int>("size") ?: 320
                        thumbnailWorker.execute {
                            val bytes = thumbnail(path, kind, size)
                            mainHandler.post { result.success(bytes) }
                        }
                    }
                    // Un fichier reçu par OMNIA Connect : sans ce signal, il
                    // n'apparaît ni dans la galerie ni dans les fichiers
                    // récents tant que le système ne repasse pas.
                    "storageVolumes" -> result.success(storageVolumes())
                    "scanFile" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.success(false)
                        } else {
                            // Dans ce bloc `apply`, `this` est le canal : le
                            // contexte attendu est l'activité.
                            MediaScannerConnection.scanFile(this@MainActivity, arrayOf(path), null, null)
                            result.success(true)
                        }
                    }
                    "revealInFileManager" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("chemin_manquant", "Chemin manquant", null)
                        } else {
                            result.success(revealInFileManager(path))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Configuration Permissions Système
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PERMISSION_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermissions" -> {
                    requestStartupPermissions(withCamera = call.argument<Boolean>("camera") == true)
                    result.success(true)
                }
                "openOverlaySettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "openAllFilesSettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "checkStatus" -> {
                    val hasCamera = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                    val canOverlay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) Settings.canDrawOverlays(this) else true
                    val isAllFilesManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) Environment.isExternalStorageManager() else true
                    result.success(mapOf(
                        "hasCamera" to hasCamera,
                        "canOverlay" to canOverlay,
                        "isAllFilesManager" to isAllFilesManager
                    ))
                }
                else -> result.notImplemented()
            }
        }

        // Installation de la mise à jour téléchargée par l'application
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "canInstallUnknownSources" -> result.success(canInstallUnknownSources())
                "openUnknownSourcesSettings" -> result.success(openUnknownSourcesSettings())
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("chemin_manquant", "Chemin de l'APK manquant", null)
                    } else {
                        result.success(installApk(path))
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // Android 8 et plus exigent que l'utilisateur autorise cette application à
    // installer des paquets « inconnus ». Sans ce réglage, l'installeur refuse
    // en silence et l'utilisateur ne comprend pas pourquoi rien ne se passe.
    private fun canInstallUnknownSources(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    private fun openUnknownSourcesSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
            )
            true
        } catch (e: Exception) {
            Log.w("OMNIA", "Réglage des sources inconnues inaccessible : ${e.message}")
            false
        }
    }

    // Confie l'APK à l'installeur du système. Ni file:// — rejeté depuis
    // Android 7 par FileUriExposedException — ni la commande shell `am`, qui
    // n'existe pas dans un processus d'application : l'URI passe par
    // FileProvider et le lancement par startActivity.
    private fun installApk(path: String): Boolean {
        val file = File(path)
        if (!file.exists()) {
            Log.w("OMNIA", "APK introuvable pour l'installation : $path")
            return false
        }
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w("OMNIA", "Installation de l'APK impossible : ${e.message}")
            false
        }
    }

    // « Ouvrir l'emplacement du fichier ». Android n'a pas d'équivalent direct :
    // on demande au gestionnaire de documents d'afficher le dossier parent, et si
    // aucune application ne sait le faire on ouvre le fichier lui-même — plutôt
    // que de ne rien faire, ce qui était le cas : l'application enregistrait une
    // intégration neutre et le menu ne produisait aucun effet, sans message.
    //
    // Un URI content:// — transmis par une autre application — ne désigne rien
    // dans une arborescence : il n'y a pas d'emplacement à montrer, on l'ouvre.
    private fun revealInFileManager(path: String): Boolean {
        if (path.startsWith("content://")) {
            return viewUri(Uri.parse(path))
        }

        val file = File(path)
        val folder = if (file.isDirectory) file else (file.parentFile ?: file)

        val folderUri = uriFor(folder)
        if (folderUri != null) {
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(folderUri, DocumentsContract.Document.MIME_TYPE_DIR)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (startSafely(intent)) return true
        }

        // Repli : ouvrir le fichier avec une application capable de le lire.
        if (file.exists() && !file.isDirectory) {
            val fileUri = uriFor(file)
            if (fileUri != null) {
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(fileUri, mimeTypeOf(file.name))
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (startSafely(intent)) return true
            }
        }
        return false
    }

    private fun viewUri(uri: Uri): Boolean {
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "*/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return startSafely(intent)
    }

    // FileProvider refuse tout chemin hors de res/xml/file_paths.xml : l'échec
    // doit rester sans conséquence, il signifie juste « pas révélable ».
    private fun uriFor(file: File): Uri? {
        return try {
            FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        } catch (e: Exception) {
            Log.w("OMNIA", "Chemin non partageable : ${e.message}")
            null
        }
    }

    private fun startSafely(intent: Intent): Boolean {
        return try {
            if (intent.resolveActivity(packageManager) == null) return false
            startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w("OMNIA", "Ouverture impossible : ${e.message}")
            false
        }
    }

    private fun mimeTypeOf(name: String): String {
        val ext = name.substringAfterLast('.', "")
        val mapped = if (ext.isNotEmpty()) {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext.lowercase())
        } else {
            null
        }
        return mapped ?: "*/*"
    }

    // Ouvre la page du système où l'image dans l'image s'autorise.
    //
    // Plusieurs constructeurs la désactivent par défaut pour chaque
    // application : sans ce raccourci, l'utilisateur doit la chercher au fond
    // des réglages, et le mini-lecteur paraît simplement cassé.
    //
    // Deux précautions ici. La garde de version enveloppe l'appel au lieu d'un
    // retour anticipé : c'est la forme que le contrôle de compatibilité du
    // build de production reconnaît à coup sûr. Et l'action est écrite en
    // toutes lettres plutôt que par sa constante, marquée API 26 — le même
    // choix a déjà été fait plus haut pour les colonnes de MediaStore, pour la
    // même raison : ce contrôle ne peut pas être vérifié hors de la CI.
    private fun openPipSettings(): Boolean {
        val uri = Uri.parse("package:$packageName")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                startActivity(Intent("android.settings.PICTURE_IN_PICTURE_SETTINGS", uri))
                return true
            } catch (e: Exception) {
                Log.w("OMNIA", "Page image dans l'image indisponible : $e")
            }
        }
        // Repli : la fiche de l'application mène à la même autorisation, et
        // cette page-là existe depuis bien plus longtemps.
        return try {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, uri))
            true
        } catch (e: Exception) {
            Log.w("OMNIA", "Aucune page de réglages joignable : $e")
            false
        }
    }

    // Ce que cet appareil sait vraiment faire pour un lecteur flottant.
    //
    // La version du système ne suffit pas : l'image dans l'image est une
    // fonction *optionnelle*. Beaucoup d'appareils d'entrée de gamme et les
    // éditions allégées d'Android ne l'ont pas, même récents. On la demandait
    // donc à des téléphones qui ne l'ont pas, et le bouton restait sans effet.
    // Interroger le système est la seule façon de couvrir tous les appareils
    // sans en connaître aucun.
    private val floatingWindow by lazy { FloatingPlayerWindow(this) }

    // --- Partage d'ecran -----------------------------------------------------

    private val screenRequest = 7312
    private var pendingScreenResult: MethodChannel.Result? = null

    // Demande l'autorisation de capture, puis lance le service.
    //
    // L'autorisation se donne dans une boite du systeme, une fois par session :
    // rien ne peut la contourner, et c'est voulu. Tant qu'elle n'est pas
    // accordee, aucune image ne sort de l'appareil.
    private fun startScreenCapture(result: MethodChannel.Result) {
        if (ScreenCaptureBridge.hasConsent) {
            relayScreenChunks()
            ScreenCaptureService.start(this)
            result.success(true)
            return
        }
        pendingScreenResult = result
        try {
            val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                as MediaProjectionManager
            startActivityForResult(manager.createScreenCaptureIntent(), screenRequest)
        } catch (e: Throwable) {
            Log.w("OMNIA", "Demande de capture impossible : " + e)
            pendingScreenResult = null
            result.success(false)
        }
    }

    // Les morceaux encodes partent vers le Dart, qui les sert sur le reseau.
    //
    // Le relais repasse par le fil principal : un canal Flutter ne s'appelle
    // que de la, et l'encodeur travaille sur son propre fil.
    private fun relayScreenChunks() {
        val principal = Handler(Looper.getMainLooper())
        ScreenCaptureBridge.onChunk = { bytes, header ->
            principal.post {
                flutterEngine?.dartExecutor?.binaryMessenger?.let {
                    MethodChannel(it, PIP_CHANNEL).invokeMethod(
                        "onScreenChunk",
                        mapOf("bytes" to bytes, "header" to header)
                    )
                }
            }
        }
        ScreenCaptureBridge.onStopped = {
            principal.post {
                flutterEngine?.dartExecutor?.binaryMessenger?.let {
                    MethodChannel(it, PIP_CHANNEL).invokeMethod("onScreenStopped", null)
                }
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != screenRequest) return
        val accorde = resultCode == RESULT_OK && data != null
        if (accorde) {
            ScreenCaptureBridge.consentResult = resultCode
            ScreenCaptureBridge.consentData = data
            relayScreenChunks()
            ScreenCaptureService.start(this)
        }
        pendingScreenResult?.success(accorde)
        pendingScreenResult = null
    }

    // L'identifiant de la surface flottante, garde tant qu'elle vit.
    private var floatingWid = 0L

    // Quand l'activite passe en arriere-plan, Flutter detruit sa propre
    // surface et media_kit remet alors sa sortie video a zero : notre
    // redirection vers la fenetre flottante est effacee, et l'image s'y fige
    // alors que le son continue. On la repose une fois cette remise a zero
    // passee — d'ou le delai, sans lequel la notre serait ecrasee aussitot.

    // La republication en attente, nommée pour pouvoir l'annuler : reposée
    // après le retour de l'application, elle renverrait l'image dans une
    // surface morte.
    private val floatingHandler = Handler(Looper.getMainLooper())
    private val republishFloating = Runnable { republishFloatingSurface() }

    override fun onResume() {
        super.onResume()
        floatingHandler.removeCallbacks(republishFloating)
        // Le mini-lecteur flottant n'a de raison d'être que pendant que
        // l'application est en arrière-plan. Dès qu'elle revient — par le
        // bouton d'agrandissement comme par l'icône du lanceur ou la liste
        // des applications — la fenêtre s'efface et l'image rentre.
        //
        // Avant, seul le bouton déclenchait ce retour : revenir autrement
        // laissait la fenêtre posée par-dessus l'application et l'image
        // figée dedans, pendant que le son continuait.
        if (!floatingWindow.isShowing) return
        floatingWindow.hide()
        floatingWid = 0L
        notifyFloating("onFloatingExpand")
    }

    override fun onPause() {
        super.onPause()
        if (!floatingWindow.isShowing) return
        floatingHandler.postDelayed(republishFloating, 700)
    }

    private fun republishFloatingSurface() {
        if (!floatingWindow.isShowing) return
        if (floatingWindow.currentVideoSurface() == null) return
        if (floatingWid == 0L) return
        flutterEngine?.dartExecutor?.binaryMessenger?.let {
            MethodChannel(it, PIP_CHANNEL).invokeMethod(
                "onFloatingSurface",
                mapOf(
                    "wid" to floatingWid,
                    "width" to floatingWindow.widthPx,
                    "height" to floatingWindow.heightPx
                )
            )
        }
    }

    // Affiche le mini-lecteur flottant, si l'autorisation est en place.
    //
    // Rend false quand elle manque ou que le systeme refuse : l'appelant doit
    // le dire a l'utilisateur, jamais echouer en silence.
    private fun showFloating(
        width: Int,
        height: Int,
        mode: String,
        scrollable: Boolean
    ): Boolean {
        if (!Settings.canDrawOverlays(this)) return false
        return floatingWindow.show(
            width,
            height,
            mode,
            scrollable,
            object : FloatingPlayerWindow.Listener {
            override fun onSurfaceReady(surface: android.view.Surface, w: Int, h: Int) {
                // Un seul identifiant par surface : en refabriquer un a chaque
                // fois fuirait une reference globale qui n'est jamais rendue.
                val wid = if (floatingWid != 0L) floatingWid else surfaceHandle(surface)
                floatingWid = wid
                if (wid == 0L) {
                    // Sans identifiant, le moteur ne peut pas viser cette
                    // surface : la fenetre restera noire, et il vaut mieux le
                    // dire au Dart que de laisser croire a une panne.
                    notifyFloating("onFloatingSurfaceLost")
                    return
                }
                flutterEngine?.dartExecutor?.binaryMessenger?.let {
                    MethodChannel(it, PIP_CHANNEL).invokeMethod(
                        "onFloatingSurface",
                        mapOf("wid" to wid, "width" to w, "height" to h)
                    )
                }
            }

            override fun onSurfaceLost() {
                floatingWid = 0L
                notifyFloating("onFloatingSurfaceLost")
            }

            override fun onExpandRequested() {
                // On ne retire pas la fenetre ici : c'est onResume qui le
                // fait, une fois l'activite revenue au premier plan. La
                // retirer d'abord detruisait sa surface alors que celle de
                // Flutter n'etait pas encore prete : la video n'avait plus
                // nulle part ou se dessiner, et la lecture semblait avoir
                // plante.
                //
                // L'activite est en « singleTask » (manifeste) : il n'en
                // existe qu'un exemplaire, celui qui joue, et c'est bien lui
                // que cette demande ramene. En « singleTop », un fichier
                // ouvert depuis un gestionnaire de fichiers vivait dans un
                // second exemplaire, et c'est l'autre — reste a l'accueil —
                // qui revenait.
                startActivity(
                    Intent(this@MainActivity, MainActivity::class.java).addFlags(
                        Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP
                    )
                )
            }

            override fun onCloseRequested() {
                floatingWindow.hide()
                notifyFloating("onFloatingClose")
            }

            override fun onTapped() {
                // La fenetre ignore l'etat de la lecture : c'est le Dart qui
                // decide s'il faut lire ou mettre en pause.
                notifyFloating("onFloatingTap")
            }

            override fun onPageTurn(direction: Int) {
                flutterEngine?.dartExecutor?.binaryMessenger?.let {
                    MethodChannel(it, PIP_CHANNEL).invokeMethod(
                        "onFloatingPageTurn",
                        mapOf("direction" to direction)
                    )
                }
            }
        }
        )
    }

    // L'identifiant que le moteur attend pour dessiner dans une surface.
    //
    // La fonction vient de media_kit_libs_android_video, dont le paquet video
    // se sert lui-meme par reflexion pour sa propre surface. On emprunte le
    // meme chemin plutot que d'ajouter du code natif a nous : c'est le meme
    // moteur qui lira cet identifiant.
    private fun surfaceHandle(surface: android.view.Surface): Long {
        return try {
            val helper = Class.forName(
                "com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper"
            )
            val method = helper.getDeclaredMethod("newGlobalObjectRef", Any::class.java)
            method.isAccessible = true
            (method.invoke(null, surface) as? Long) ?: 0L
        } catch (e: Throwable) {
            Log.w("OMNIA", "Identifiant de surface indisponible : " + e)
            0L
        }
    }

    private fun notifyFloating(method: String) {
        flutterEngine?.dartExecutor?.binaryMessenger?.let {
            MethodChannel(it, PIP_CHANNEL).invokeMethod(method, null)
        }
    }

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    // Ouvre la page de l'autorisation « afficher au-dessus des autres
    // applications » : c'est celle qu'utilisent les lecteurs flottants des
    // appareils dépourvus d'image dans l'image.
    private fun requestOverlayPermission(): Boolean {
        if (Settings.canDrawOverlays(this)) return true
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName")
                )
            )
            true
        } catch (e: Exception) {
            Log.w("OMNIA", "Page d'autorisation de superposition injoignable : $e")
            false
        }
    }

    private fun enterPipMode(width: Int, height: Int): Boolean {
        // Inutile d'essayer sur un appareil qui n'a pas la fonction : l'appel
        // échouerait, et c'est ce silence qui faisait croire à un bouton mort.
        if (!pipSupported()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                // Bornage strict du ratio [1:2.39 à 2.39:1] imposé par le framework Android
                val ratio = (width.toDouble() / height.toDouble()).coerceIn(0.42, 2.38)
                val clampedW = (ratio * 100).toInt().coerceIn(42, 238)
                val clampedH = 100
                val rational = Rational(clampedW, clampedH)
                val builder = PictureInPictureParams.Builder()
                    .setAspectRatio(rational)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    builder.setAutoEnterEnabled(true)
                }
                return enterPictureInPictureMode(builder.build())
            } catch (e: Exception) {
                Log.w("OMNIA", "Passage en PiP refusé avec ces paramètres : $e")
                try {
                    @Suppress("DEPRECATION")
                    enterPictureInPictureMode()
                    return true
                } catch (e2: Exception) {
                    return false
                }
            }
        }
        return false
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        flutterEngine?.dartExecutor?.binaryMessenger?.let {
            MethodChannel(it, PIP_CHANNEL).invokeMethod("onPipModeChanged", isInPictureInPictureMode)
        }
    }
}
