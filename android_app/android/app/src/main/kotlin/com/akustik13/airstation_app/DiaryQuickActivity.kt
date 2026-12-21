package com.akustik13.airstation_app

import android.app.Activity
import android.app.TimePickerDialog
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextView
import android.widget.Toast
import es.antonborri.home_widget.HomeWidgetPlugin
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar
import java.util.TimeZone

/** Вікно швидкої відмітки з віджета «Як ви?» поверх робочого столу (без запуску Flutter).
 *  Повзунок на кожну шкалу (тягнемо — смайлик і слово міняються), ліки чипами, час «зараз» або свій.
 *  Кожне збереження — окремий запис зі своїм часом, тож «зранку ок, увечері голова» видно в аналізі.
 *  Запис іде в DiaryWidget (SAVE) — він надсилає на сервер або ставить у чергу. */
class DiaryQuickActivity : Activity() {
    private val values = HashMap<String, Int>()
    private val chosenMeds = LinkedHashSet<String>()
    private var atMs = 0L // 0 = зараз
    private lateinit var timeView: TextView
    private lateinit var saveView: TextView

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun round(color: Int, radiusDp: Int, stroke: Int = 0): GradientDrawable =
        GradientDrawable().apply {
            setColor(color)
            setCornerRadius(dp(radiusDp).toFloat())
            if (stroke != 0) setStroke(dp(1), stroke)
        }

    private fun text(s: String, size: Float, color: Int = Color.WHITE, bold: Boolean = false): TextView =
        TextView(this).apply {
            text = s
            textSize = size
            setTextColor(color)
            if (bold) setTypeface(typeface, Typeface.BOLD)
        }

    private fun hhmm(ms: Long): String = android.text.format.DateFormat.format("HH:mm", ms).toString()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val d = HomeWidgetPlugin.getData(this)
        val rows = DiaryWidget.rows(d)
        val today = DiaryWidget.today(d)
        val medsFirst = intent.getBooleanExtra("meds", false)

        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(16), dp(18), dp(12))
            background = round(0xF2183A3A.toInt(), 24)
        }
        // заголовок + час
        val head = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setGravity(Gravity.CENTER_VERTICAL)
        }
        head.addView(text("💚 Як ви зараз?", 18f, bold = true), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        timeView = text("", 14f).apply {
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = round(0x33FFFFFF, 16)
            setOnClickListener { pickTime() }
        }
        head.addView(timeView)
        col.addView(head)
        col.addView(text("Час — коли це було. Можна змінити, якщо відмічаєте пізніше.", 12f, 0x99FFFFFF.toInt()).apply {
            setPadding(0, dp(4), 0, dp(6))
        })
        showTime()

        // ліки (зверху, якщо відкрили через 💊)
        val medsBox = medsSection(d)
        if (medsFirst) col.addView(medsBox)

        for ((r, key) in rows.withIndex()) col.addView(rateRow(DiaryWidget.label(d, r, key), key, today.optInt(key, 0)))

        if (!medsFirst) col.addView(medsBox)
        col.addView(actsSection(d))

        // кнопки
        val btns = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setGravity(Gravity.END)
            setPadding(0, dp(14), 0, 0)
        }
        btns.addView(text("Скасувати", 15f, 0xCCFFFFFF.toInt()).apply {
            setPadding(dp(16), dp(10), dp(16), dp(10))
            setOnClickListener { finish() }
        })
        saveView = text("Зберегти", 15f, bold = true).apply {
            setPadding(dp(22), dp(10), dp(22), dp(10))
            background = round(0xFF2E7D5B.toInt(), 20)
            setOnClickListener { save() }
        }
        btns.addView(saveView)
        col.addView(btns)
        updateSave()

        val scroll = ScrollView(this).apply { addView(col) }
        setContentView(scroll)
        window.setLayout((resources.displayMetrics.widthPixels * 0.94).toInt(), ViewGroup.LayoutParams.WRAP_CONTENT)
        window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
    }

    /** Рядок шкали: підпис, великий смайлик і слово, повзунок 1..5. Не чіпали — у запис не йде. */
    private fun rateRow(label: String, key: String, before: Int): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(6))
            background = round(0x1FFFFFFF, 16)
        }
        val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        lp.topMargin = dp(8)
        box.layoutParams = lp
        val top = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setGravity(Gravity.CENTER_VERTICAL)
        }
        top.addView(text(label, 14f), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val word = text(
            if (before in 1..5) "раніше: ${DiaryWidget.word(key, before)}" else "потягніть",
            13f,
            0x99FFFFFF.toInt(),
        )
        val face = text("·", 30f).apply { setPadding(dp(8), 0, 0, 0) }
        top.addView(word)
        top.addView(face)
        box.addView(top)
        val bar = SeekBar(this).apply {
            max = 4
            progress = if (before in 1..5) before - 1 else 2
            alpha = 0.55f
            setPadding(dp(14), dp(10), dp(14), dp(10))
        }
        fun pick(p: Int) {
            val v = p.coerceIn(0, 4) + 1
            values[key] = v
            face.text = DiaryWidget.FACES[v]
            word.text = DiaryWidget.word(key, v)
            word.setTextColor(
                when (v) {
                    1 -> 0xFFFF8A80.toInt()
                    2 -> 0xFFFFB74D.toInt()
                    3 -> 0xFFFFE082.toInt()
                    else -> 0xFFA5D6A7.toInt()
                },
            )
            bar.alpha = 1f
            updateSave()
        }
        bar.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar, p: Int, fromUser: Boolean) {
                if (fromUser) pick(p)
            }
            override fun onStartTrackingTouch(s: SeekBar) = pick(s.progress)
            override fun onStopTrackingTouch(s: SeekBar) = pick(s.progress)
        })
        box.addView(bar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44)))
        val ends = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        ends.addView(text("😣 погано", 11f, 0x80FFFFFF.toInt()), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        ends.addView(text("добре 😄", 11f, 0x80FFFFFF.toInt()))
        box.addView(ends)
        return box
    }

    /** Ліки: чипи, можна кілька. Сьогоднішні прийоми — під ними. */
    private fun medsSection(d: android.content.SharedPreferences): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(10))
            background = round(0x1FFFFFFF, 16)
        }
        val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        lp.topMargin = dp(8)
        box.layoutParams = lp
        box.addView(text("💊 Приймали ліки?", 14f))
        val meds = DiaryWidget.meds(d)
        // по два чипи в рядок — влазить на вузьких екранах
        var line: LinearLayout? = null
        for ((i, m) in meds.withIndex()) {
            if (i % 2 == 0) {
                line = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                box.addView(line)
            }
            val chip = text("${m.second} ${m.third}", 13f).apply {
                setPadding(dp(10), dp(8), dp(10), dp(8))
                maxLines = 1
                ellipsize = android.text.TextUtils.TruncateAt.END
                background = round(0x26FFFFFF, 18, 0x40FFFFFF)
            }
            chip.setOnClickListener {
                if (!chosenMeds.remove(m.first)) chosenMeds.add(m.first)
                val on = chosenMeds.contains(m.first)
                chip.background = if (on) round(0xFFB9770E.toInt(), 18, 0xFFFFD180.toInt()) else round(0x26FFFFFF, 18, 0x40FFFFFF)
                updateSave()
            }
            val clp = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            clp.setMargins(0, dp(6), if (i % 2 == 0) dp(6) else 0, 0)
            line?.addView(chip, clp)
        }
        if (meds.size % 2 == 1) line?.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        val taken = DiaryWidget.medsLine(DiaryWidget.medsToday(d))
        if (taken.isNotEmpty()) {
            box.addView(text("Сьогодні: $taken", 12f, 0xB3FFE0B2.toInt()).apply { setPadding(0, dp(6), 0, 0) })
        }
        return box
    }

    /** «Чим займалися?» — згорнуто, тап по заголовку розгортає чипи (щоб вікно не було довгим). */
    private fun actsSection(d: android.content.SharedPreferences): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(10))
            background = round(0x1FFFFFFF, 16)
        }
        val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        lp.topMargin = dp(8)
        box.layoutParams = lp
        val head = text("🏃 Чим займалися?  ▾", 14f)
        box.addView(head)
        val chips = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        chips.addView(text("Спортзал, прогулянка… — подивлюся, як це впливає того ж дня", 12f, 0x99FFFFFF.toInt()).apply {
            setPadding(0, dp(4), 0, 0)
        })
        val acts = DiaryWidget.acts(d)
        var line: LinearLayout? = null
        for ((i, m) in acts.withIndex()) {
            if (i % 2 == 0) {
                line = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                chips.addView(line)
            }
            val chip = text("${m.second} ${m.third}", 13f).apply {
                setPadding(dp(10), dp(8), dp(10), dp(8))
                maxLines = 1
                ellipsize = android.text.TextUtils.TruncateAt.END
                background = round(0x26FFFFFF, 18, 0x40FFFFFF)
            }
            chip.setOnClickListener {
                if (!chosenMeds.remove(m.first)) chosenMeds.add(m.first)
                val on = chosenMeds.contains(m.first)
                chip.background = if (on) round(0xFF2E7D5B.toInt(), 18, 0xFFA5D6A7.toInt()) else round(0x26FFFFFF, 18, 0x40FFFFFF)
                updateSave()
            }
            val clp = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            clp.setMargins(0, dp(6), if (i % 2 == 0) dp(6) else 0, 0)
            line?.addView(chip, clp)
        }
        if (acts.size % 2 == 1) line?.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        box.addView(chips)
        head.setOnClickListener {
            val open = chips.visibility != View.VISIBLE
            chips.visibility = if (open) View.VISIBLE else View.GONE
            head.text = if (open) "🏃 Чим займалися?  ▴" else "🏃 Чим займалися?  ▾"
        }
        return box
    }

    private fun showTime() {
        timeView.text = if (atMs == 0L) "🕐 Зараз, ${hhmm(System.currentTimeMillis())} ▾" else "🕐 ${hhmm(atMs)} ▾"
    }

    private fun pickTime() {
        val c = Calendar.getInstance()
        if (atMs != 0L) c.timeInMillis = atMs
        TimePickerDialog(this, { _, h, m ->
            val t = Calendar.getInstance()
            t.set(Calendar.HOUR_OF_DAY, h)
            t.set(Calendar.MINUTE, m)
            t.set(Calendar.SECOND, 0)
            t.set(Calendar.MILLISECOND, 0)
            // пізніше, ніж зараз — значить учора (відмічаємо після півночі)
            if (t.timeInMillis > System.currentTimeMillis() + 60_000L) t.add(Calendar.DAY_OF_MONTH, -1)
            atMs = if (Math.abs(t.timeInMillis - System.currentTimeMillis()) < 60_000L) 0L else t.timeInMillis
            showTime()
        }, c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE), true).show()
    }

    private fun updateSave() {
        val ok = values.isNotEmpty() || chosenMeds.isNotEmpty()
        saveView.alpha = if (ok) 1f else 0.45f
    }

    private fun save() {
        if (values.isEmpty() && chosenMeds.isEmpty()) {
            Toast.makeText(this, "Потягніть повзунок, оберіть ліки чи заняття", Toast.LENGTH_SHORT).show()
            return
        }
        val d = HomeWidgetPlugin.getData(this)
        val ts = if (atMs == 0L) System.currentTimeMillis() else atMs
        val scores = JSONObject()
        for ((k, v) in values) if (k != "well" && k != "mood") scores.put(k, v)
        val body = JSONObject()
            .put("well", values["well"] ?: JSONObject.NULL)
            .put("mood", values["mood"] ?: JSONObject.NULL)
            .put("scores", scores)
            .put("tags", JSONArray(chosenMeds.toList()))
            .put("note", "")
            .put("person", d.getString("d_person", "") ?: "")
            .put("ts", ts / 1000)
            .put("tz", TimeZone.getDefault().getOffset(ts) / 60000)
            .put("src", "widget")
        sendBroadcast(Intent(this, DiaryWidget::class.java).setAction(DiaryWidget.SAVE).putExtra("body", body.toString()))
        Toast.makeText(this, "Збережено о ${hhmm(ts)}", Toast.LENGTH_SHORT).show()
        finish()
    }
}
