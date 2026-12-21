package com.example.voice_memory_app

import android.animation.ObjectAnimator
import android.animation.PropertyValuesHolder
import android.animation.ValueAnimator
import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextClock
import android.widget.TextView
import com.gdelataillade.alarm.alarm.AlarmReceiver
import com.gdelataillade.alarm.alarm.AlarmService

class AlarmRingActivity : Activity() {

    private var alarmId: Int = 0
    private var alarmTitle: String = "Katch Reminder"
    private var alarmBody: String = "A scheduled reminder is due!"
    private var stopLabel: String = "Stop Alarm"
    private var snoozeLabel: String? = "Snooze 10m"

    private var screenWakeLock: PowerManager.WakeLock? = null
    private var pulseAnimator: ObjectAnimator? = null
    private val handler = Handler(Looper.getMainLooper())
    private var openedAtMillis: Long = 0L
    private var isDismissing: Boolean = false

    private lateinit var badgeText: TextView
    private lateinit var bodyText: TextView
    private lateinit var stopButton: Button
    private lateinit var snoozeButton: Button
    private lateinit var rootView: FrameLayout
    private lateinit var pulseCircle: View

    private val ringWatcher = object : Runnable {
        override fun run() {
            if (isDismissing || isFinishing) return
            val elapsed = System.currentTimeMillis() - openedAtMillis
            // Give the audio player 3s to start before auto-closing when silent
            if (elapsed > 3000L && alarmId != 0) {
                val ringing = try {
                    AlarmService.ringingAlarmIds
                } catch (_: Exception) {
                    emptyList()
                }
                if (!ringing.contains(alarmId)) {
                    finishSafely()
                    return
                }
            }
            handler.postDelayed(this, 600L)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableLockScreenWake()
        readExtras(intent)
        openedAtMillis = System.currentTimeMillis()
        buildUi()
        startPulse()
        handler.postDelayed(ringWatcher, 1200L)
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        if (intent == null) return
        setIntent(intent)
        readExtras(intent)
        openedAtMillis = System.currentTimeMillis()
        isDismissing = false
        applyContent()
    }

    override fun onDestroy() {
        handler.removeCallbacks(ringWatcher)
        pulseAnimator?.cancel()
        releaseWakeLock()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun enableLockScreenWake() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            if (km != null && !km.isDeviceSecure) {
                km.requestDismissKeyguard(this, null)
            }
        } else {
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null && screenWakeLock == null) {
                screenWakeLock = pm.newWakeLock(
                    PowerManager.SCREEN_BRIGHT_WAKE_LOCK or
                        PowerManager.ACQUIRE_CAUSES_WAKEUP or
                        PowerManager.ON_AFTER_RELEASE,
                    "katch:AlarmScreenWakeLock"
                ).apply {
                    setReferenceCounted(false)
                    acquire(60_000L)
                }
            }
        } catch (_: Exception) {
            // Safe fallback if OEM restricts bright wake locks
        }
    }

    private fun releaseWakeLock() {
        try {
            if (screenWakeLock?.isHeld == true) {
                screenWakeLock?.release()
            }
        } catch (_: Exception) {
        } finally {
            screenWakeLock = null
        }
    }

    private fun readExtras(intent: Intent?) {
        if (intent == null) return
        alarmId = intent.getIntExtra(AlarmService.EXTRA_ALARM_ID, alarmId)
        alarmTitle = intent.getStringExtra(AlarmService.EXTRA_ALARM_TITLE)
            ?.takeIf { it.isNotBlank() } ?: "Katch Reminder"
        alarmBody = intent.getStringExtra(AlarmService.EXTRA_ALARM_BODY)
            ?.takeIf { it.isNotBlank() } ?: "A scheduled reminder is due!"
        stopLabel = intent.getStringExtra(AlarmService.EXTRA_ALARM_STOP_LABEL)
            ?.takeIf { it.isNotBlank() } ?: "Stop Alarm"
        snoozeLabel = intent.getStringExtra(AlarmService.EXTRA_ALARM_SNOOZE_LABEL)
            ?.takeIf { it.isNotBlank() }
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()

    private fun buildUi() {
        rootView = FrameLayout(this)

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), dp(48), dp(24), dp(36))
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        }

        // Top badge
        badgeText = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.WHITE)
            typeface = Typeface.DEFAULT_BOLD
            letterSpacing = 0.1f
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        container.addView(
            badgeText,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply {
                gravity = Gravity.CENTER_HORIZONTAL
            }
        )

        // Spacer
        container.addView(View(this), LinearLayout.LayoutParams(1, 0, 1f))

        // Pulsing circle + alarm icon
        val iconHolder = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(dp(132), dp(132)).apply {
                gravity = Gravity.CENTER_HORIZONTAL
            }
        }
        pulseCircle = View(this).apply {
            layoutParams = FrameLayout.LayoutParams(dp(132), dp(132), Gravity.CENTER)
        }
        val innerCircle = FrameLayout(this).apply {
            layoutParams = FrameLayout.LayoutParams(dp(88), dp(88), Gravity.CENTER)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#6750A4"))
            }
        }
        val alarmIcon = ImageView(this).apply {
            setImageResource(android.R.drawable.ic_lock_idle_alarm)
            setColorFilter(Color.WHITE)
            layoutParams = FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER)
        }
        innerCircle.addView(alarmIcon)
        iconHolder.addView(pulseCircle)
        iconHolder.addView(innerCircle)
        container.addView(iconHolder)

        // Live clock
        val clockTime = TextClock(this).apply {
            format12Hour = "h:mm"
            format24Hour = "HH:mm"
            textSize = 62f
            setTextColor(Color.WHITE)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(0, dp(24), 0, 0)
        }
        container.addView(clockTime)

        val clockDate = TextClock(this).apply {
            format12Hour = "a · EEEE, MMM d"
            format24Hour = "EEEE, MMM d"
            textSize = 15f
            setTextColor(Color.parseColor("#B3FFFFFF"))
            gravity = Gravity.CENTER
            setPadding(0, dp(4), 0, 0)
        }
        container.addView(clockDate)

        // Reminder text
        bodyText = TextView(this).apply {
            textSize = 22f
            setTextColor(Color.WHITE)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            maxLines = 3
            setPadding(dp(8), dp(28), dp(8), 0)
        }
        container.addView(bodyText)

        // Spacer
        container.addView(View(this), LinearLayout.LayoutParams(1, 0, 1f))

        // Primary Stop button
        stopButton = Button(this).apply {
            isAllCaps = false
            textSize = 18f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.BLACK)
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(30).toFloat()
                setColor(Color.WHITE)
            }
            setOnClickListener { sendStopBroadcast() }
        }
        container.addView(
            stopButton,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(60))
        )

        // Snooze button
        snoozeButton = Button(this).apply {
            isAllCaps = false
            textSize = 15f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(25).toFloat()
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), Color.parseColor("#73FFFFFF"))
            }
            setOnClickListener { sendSnoozeBroadcast() }
        }
        container.addView(
            snoozeButton,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(50)).apply {
                topMargin = dp(12)
            }
        )

        // Open in Katch secondary link
        val openAppBtn = TextView(this).apply {
            text = "Open in Katch for more options"
            textSize = 13f
            setTextColor(Color.parseColor("#A6FFFFFF"))
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(16), dp(12), dp(4))
            setOnClickListener { openMainApp() }
        }
        container.addView(openAppBtn)

        rootView.addView(container)
        setContentView(rootView)
        applyContent()
    }

    private fun applyContent() {
        val isOverdue = alarmTitle.contains("overdue", ignoreCase = true)
        val topColor = if (isOverdue) Color.parseColor("#2B0F10") else Color.parseColor("#1A1429")
        val accent = if (isOverdue) Color.parseColor("#B3261E") else Color.parseColor("#6750A4")

        rootView.background = GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(topColor, Color.BLACK)
        )
        badgeText.text = if (isOverdue) "OVERDUE ALARM" else "ALARM RINGING"
        badgeText.background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(20).toFloat()
            setColor(Color.argb(65, Color.red(accent), Color.green(accent), Color.blue(accent)))
            setStroke(dp(1), Color.argb(140, Color.red(accent), Color.green(accent), Color.blue(accent)))
        }
        pulseCircle.background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.argb(70, Color.red(accent), Color.green(accent), Color.blue(accent)))
        }

        bodyText.text = alarmBody
        stopButton.text = stopLabel

        if (!snoozeLabel.isNullOrBlank()) {
            snoozeButton.visibility = View.VISIBLE
            snoozeButton.text = snoozeLabel
        } else {
            snoozeButton.visibility = View.GONE
        }
    }

    private fun startPulse() {
        val scaleX = PropertyValuesHolder.ofFloat(View.SCALE_X, 0.92f, 1.16f)
        val scaleY = PropertyValuesHolder.ofFloat(View.SCALE_Y, 0.92f, 1.16f)
        val alpha = PropertyValuesHolder.ofFloat(View.ALPHA, 0.5f, 1.0f)
        pulseAnimator = ObjectAnimator.ofPropertyValuesHolder(pulseCircle, scaleX, scaleY, alpha).apply {
            duration = 950L
            repeatCount = ValueAnimator.INFINITE
            repeatMode = ValueAnimator.REVERSE
            start()
        }
    }

    private fun sendStopBroadcast() {
        if (isDismissing) return
        isDismissing = true
        if (alarmId != 0) {
            val stopIntent = Intent(this, AlarmReceiver::class.java).apply {
                action = AlarmReceiver.ACTION_ALARM_STOP
                putExtra("id", alarmId)
            }
            sendBroadcast(stopIntent)
        }
        finishSafely()
    }

    private fun sendSnoozeBroadcast() {
        if (isDismissing) return
        isDismissing = true
        if (alarmId != 0) {
            val snoozeIntent = Intent(this, AlarmReceiver::class.java).apply {
                action = AlarmReceiver.ACTION_ALARM_SNOOZE
                putExtra("id", alarmId)
            }
            sendBroadcast(snoozeIntent)
        }
        finishSafely()
    }

    private fun openMainApp() {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        if (launchIntent != null) {
            startActivity(launchIntent)
        }
        finishSafely()
    }

    private fun finishSafely() {
        handler.removeCallbacks(ringWatcher)
        releaseWakeLock()
        finish()
    }
}
