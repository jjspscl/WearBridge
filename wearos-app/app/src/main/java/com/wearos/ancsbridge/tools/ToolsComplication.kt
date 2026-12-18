package com.wearos.ancsbridge.tools

import android.app.PendingIntent
import android.content.Intent
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationText
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.NoDataComplicationData
import androidx.wear.watchface.complications.data.PlainComplicationText
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceService
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import com.wearos.ancsbridge.ui.MainActivity

/** Short-text complication whose tap opens MainActivity on the Tools screen. */
class ToolsComplicationService : ComplicationDataSourceService() {

    override fun onComplicationRequest(
        request: ComplicationRequest,
        listener: ComplicationDataSourceService.ComplicationRequestListener
    ) {
        val data = if (request.complicationType == ComplicationType.SHORT_TEXT) {
            buildData()
        } else {
            NoDataComplicationData()
        }
        listener.onComplicationData(data)
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? =
        if (type == ComplicationType.SHORT_TEXT) buildData() else null

    private fun buildData(): ComplicationData {
        val intent = Intent(this, MainActivity::class.java)
            .putExtra(ToolsTileService.EXTRA_OPEN_TOOLS, true)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val tap = PendingIntent.getActivity(
            this, REQUEST_CODE, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val text: ComplicationText = PlainComplicationText.Builder(LABEL).build()
        return ShortTextComplicationData.Builder(text, text)
            .setTapAction(tap)
            .build()
    }

    companion object {
        private const val LABEL = "Tools"
        private const val REQUEST_CODE = 0x7001
    }
}
