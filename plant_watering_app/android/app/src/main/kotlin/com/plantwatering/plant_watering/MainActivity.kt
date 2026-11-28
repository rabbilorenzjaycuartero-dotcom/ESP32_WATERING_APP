package com.plantwatering.plant_watering

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

// The ESP32 access point has no internet, so Android keeps routing app traffic
// over mobile data and 192.168.4.1 is unreachable. Bind the app to Wi-Fi
// whenever a Wi-Fi network (with or without internet) is connected.
class MainActivity : FlutterActivity() {
    private var connectivityManager: ConnectivityManager? = null

    private val wifiCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            connectivityManager?.bindProcessToNetwork(network)
        }

        override fun onLost(network: Network) {
            val cm = connectivityManager ?: return
            if (cm.boundNetworkForProcess == network) cm.bindProcessToNetwork(null)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        connectivityManager = cm
        val wifiRequest = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        cm.registerNetworkCallback(wifiRequest, wifiCallback)
    }

    override fun onDestroy() {
        connectivityManager?.let {
            it.unregisterNetworkCallback(wifiCallback)
            it.bindProcessToNetwork(null)
        }
        super.onDestroy()
    }
}
