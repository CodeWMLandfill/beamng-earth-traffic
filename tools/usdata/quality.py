"""Data-quality score (0-100) and grade (A-E) for one piece of road. The game's debug window shows both, with the
parts they come from. Keep in step with grade() in mod/lua/ge/extensions/hwTraffic/usdata.lua.

  resolution  how the daily volume is known       hourly detector 50, AADT 35, AADT borrowed nearby 20,
                                                    flow model 15, default 5
  profile     where the hour-by-hour shape is from  own detector 25, state TMAS group 20, national TMAS 12, default 5
  age         years between the data and the build  0-2: 25, 3-5: 15, 6-10: 8, older or unknown: 3
  grade       A >= 85, B >= 70, C >= 55, D >= 35, else E
"""
RES_POINTS = {'detector': 50, 'aadt': 35, 'transfer': 20, 'model': 15, 'default': 5}
PROF_POINTS = {'own': 25, 'state': 20, 'national': 12, 'default': 5}
RES_LABEL = {'detector': 'hourly detector counts', 'aadt': 'AADT + typical profile',
             'transfer': 'AADT borrowed from a nearby road + profile',
             'model': 'AADT predicted by the flow model + profile', 'default': 'OSM default (lanes x typical volume)'}


def age_points(year, now_year):
    if not year:
        return 3
    d = now_year - year
    return 25 if d <= 2 else 15 if d <= 5 else 8 if d <= 10 else 3


def grade_of(score):
    return 'A' if score >= 85 else 'B' if score >= 70 else 'C' if score >= 55 else 'D' if score >= 35 else 'E'


def score(res, prof, year, now_year):
    s = RES_POINTS[res] + PROF_POINTS[prof] + age_points(year, now_year)
    return s, grade_of(s)
