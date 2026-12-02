"""Weather for the gadget from Open-Meteo (free, no key; only the coordinates are sent).

fetch() returns the protocol lines: one W (now) and six H (the next hours), see firmware/main/link.c.
"""
import json
import urllib.request
from datetime import datetime

CITY = "Brasília"
LAT, LON = -15.79, -47.88
TZ = "America/Sao_Paulo"
URL = ("https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}"
       "&current=temperature_2m,weather_code,is_day"
       "&hourly=temperature_2m,weather_code,is_day"
       "&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max"
       "&timezone={tz}&forecast_days=2")

# WMO weather codes -> (icon kind, text)
CODES = {
    0: ("sol", "Céu limpo"), 1: ("parcial", "Poucas nuvens"), 2: ("parcial", "Parcialmente nublado"),
    3: ("nublado", "Nublado"), 45: ("nublado", "Neblina"), 48: ("nublado", "Neblina"),
    51: ("chuva", "Garoa fraca"), 53: ("chuva", "Garoa"), 55: ("chuva", "Garoa forte"),
    56: ("chuva", "Garoa congelante"), 57: ("chuva", "Garoa congelante"),
    61: ("chuva", "Chuva fraca"), 63: ("chuva", "Chuva"), 65: ("chuva", "Chuva forte"),
    66: ("chuva", "Chuva congelante"), 67: ("chuva", "Chuva congelante"),
    71: ("neve", "Neve fraca"), 73: ("neve", "Neve"), 75: ("neve", "Neve forte"), 77: ("neve", "Granizo fino"),
    80: ("chuva", "Pancadas de chuva"), 81: ("chuva", "Pancadas de chuva"), 82: ("chuva", "Pancadas fortes"),
    85: ("neve", "Pancadas de neve"), 86: ("neve", "Pancadas de neve"),
    95: ("tempestade", "Trovoadas"), 96: ("tempestade", "Trovoadas com granizo"),
    99: ("tempestade", "Trovoadas com granizo"),
}


def kind_text(code, is_day):
    kind, text = CODES.get(int(code), ("nublado", "Nublado"))
    if not is_day and kind in ("sol", "parcial"):
        kind = "noite"
        text = "Noite limpa" if code == 0 else text
    return kind, text


def fetch():
    url = URL.format(lat=LAT, lon=LON, tz=TZ.replace("/", "%2F"))
    with urllib.request.urlopen(url, timeout=15) as r:
        d = json.load(r)
    cur, daily, hourly = d["current"], d["daily"], d["hourly"]
    kind, text = kind_text(cur["weather_code"], cur["is_day"])
    detail = "máx {}° · mín {}° · chuva {}%".format(round(daily["temperature_2m_max"][0]),
                                                  round(daily["temperature_2m_min"][0]),
                                                  daily["precipitation_probability_max"][0])
    lines = ["W\t{}\t{}°\t{}\t{}\t{}".format(CITY.upper(), round(cur["temperature_2m"]), kind, text, detail)]
    now = datetime.fromisoformat(cur["time"]).replace(minute=0)
    times = [datetime.fromisoformat(t) for t in hourly["time"]]
    start = next(i for i, t in enumerate(times) if t > now)
    for col, i in enumerate(range(start, start + 6)):
        k, _ = kind_text(hourly["weather_code"][i], hourly["is_day"][i])
        lines.append("H\t{}\t{}h\t{}\t{}°".format(col, times[i].hour, k, round(hourly["temperature_2m"][i])))
    return lines


if __name__ == "__main__":
    print("\n".join(fetch()))
