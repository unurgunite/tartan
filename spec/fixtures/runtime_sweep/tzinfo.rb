require "tzinfo"
tz = TZInfo::Timezone.get("America/New_York")
tz.identifier; tz.canonical_identifier
tz.period_for_utc(Time.utc(2020,1,1)) rescue nil
tz.utc_to_local(Time.utc(2020,1,1)) rescue nil
tz.local_to_utc(Time.utc(2020,1,1)) rescue nil
TZInfo::Timezone.all_identifiers.length rescue nil
TZInfo::Timezone.get("UTC").identifier rescue nil
TZInfo::TransitionData::Period.new rescue nil
puts "ok"
