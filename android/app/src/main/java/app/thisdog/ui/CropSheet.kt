package app.thisdog.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.i18n.L
import app.thisdog.model.AvatarCrop
import kotlin.math.roundToInt

/**
 * Das Zuschneiden-Blatt nach der Fotoauswahl: ein quadratischer Rahmen, darin der Kreis, wie das Bild in der App
 * erscheint. Zwei Finger zoomen (das Foto füllt mindestens den Rahmen, höchstens 4×) und verschieben. Eine eigene
 * Ansicht statt einer Bibliothek – die Rechnung steckt in [AvatarCrop], damit Rahmen und Ergebnis dasselbe zeigen.
 */
@Composable
fun CropSheet(photo: Bitmap, onCancel: () -> Unit, onDone: (AvatarCrop.Square) -> Unit) {
    val p = LocalPalette.current
    val image = remember(photo) { photo.asImageBitmap() }
    var zoom by remember(photo) { mutableFloatStateOf(1f) }
    var x by remember(photo) { mutableFloatStateOf(0f) }
    var y by remember(photo) { mutableFloatStateOf(0f) }
    androidx.compose.ui.window.Dialog(onCancel, androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Column(Modifier.fillMaxSize().background(Color.Black).windowInsetsPadding(WindowInsets.safeDrawing).padding(horizontal = 16.dp, vertical = 12.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Text(L.t("Ausschnitt"), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 24.sp, color = Color.White, modifier = Modifier.padding(top = 8.dp))
            Text(L.t("Mit zwei Fingern zoomen, mit einem verschieben. Im Kreis steht, was alle in der App sehen."), fontSize = 15.sp, color = Color.White.copy(alpha = .7f), textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 4.dp))
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                val side = minOf(maxWidth, maxHeight - 24.dp, 440.dp)
                Canvas(Modifier.size(side).clipToBounds()
                    .semantics { contentDescription = L.t("Foto im Rahmen") }
                    .pointerInput(photo) {
                        detectTransformGestures { _, pan, gesture, _ ->
                            val frame = size.width.toFloat().coerceAtLeast(1f)
                            // Beim Zoomen bleibt, was in der Mitte steht, in der Mitte: Die Verschiebung wächst mit.
                            val z = (zoom * gesture).coerceIn(1f, AvatarCrop.MAX_ZOOM)
                            val k = z / zoom
                            val (_, cx, cy) = AvatarCrop.clamp(photo.width, photo.height, z, x * k + pan.x / frame, y * k + pan.y / frame)
                            zoom = z; x = cx; y = cy
                        }
                    }) {
                    val frame = size.width
                    val short = minOf(photo.width, photo.height).toFloat()
                    val scale = frame * zoom / short
                    val w = photo.width * scale; val h = photo.height * scale
                    drawImage(image, IntOffset.Zero, IntSize(photo.width, photo.height),
                        IntOffset((frame / 2 + x * frame - w / 2).roundToInt(), (frame / 2 + y * frame - h / 2).roundToInt()), IntSize(w.roundToInt(), h.roundToInt()))
                    // Außerhalb des Kreises abgedunkelt: So sieht man, was in der App vom Bild bleibt.
                    val circle = Path().apply { addOval(androidx.compose.ui.geometry.Rect(Offset.Zero, Size(frame, frame))) }
                    clipPath(circle, ClipOp.Difference) { drawRect(Color.Black.copy(alpha = .55f)) }
                    drawCircle(Color.White.copy(alpha = .9f), frame / 2, style = Stroke(2.dp.toPx()))
                    drawRect(Color.White.copy(alpha = .35f), style = Stroke(1.dp.toPx()))
                }
            }
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                // Auf Schwarz: Leise mit heller Kontur, Bestätigen in der hellen Fassung (wie im Dunkelmodus).
                CapsuleButton(L.t("Abbrechen"), Color.Transparent, DarkPalette.ink, DarkPalette.line, Modifier.weight(1f), true, null, onCancel)
                CapsuleButton(L.t("Übernehmen"), DarkPalette.confirm, DarkPalette.onConfirm, null, Modifier.weight(1f), true, null) { onDone(AvatarCrop.square(photo.width, photo.height, zoom, x, y)) }
            }
        }
    }
}
