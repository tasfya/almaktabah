class AddTrackAndLevelToPrograms < ActiveRecord::Migration[8.1]
  # Program enum values: ashbal 0, aqeedah 1, fiqh 2, tafsir 3, seerah 4,
  # tazkiyah 5, hadith 6, seasonal 7.
  PLACEMENTS = {
    "برنامج-الأشبال-العلمي" => [ 0, nil ],
    "متون-التوحيد-وأصول-الإيمان-المستوى-الأول-في-العقيدة" => [ 1, 1 ],
    "برنامج-العقيدة-المستوى-الثاني" => [ 1, 2 ],
    "برنامج-العقيدة-المستوى-الثالث" => [ 1, 3 ],
    "برنامج-العقيدة-المستوى-الرابع" => [ 1, 4 ],
    "برنامج-العقيدة-المستوى-الخامس" => [ 1, 5 ],
    "برنامج-الفقه" => [ 2, nil ],
    "برنامج-فقه-الصلاة" => [ 2, nil ],
    "برنامج-التفسير-وعلوم-القرآن" => [ 3, nil ],
    "برنامج-السيرة-النبوية" => [ 4, nil ],
    "برنامج-أعمال-القلوب" => [ 5, nil ],
    "برنامج-الآداب-والأخلاق" => [ 5, nil ],
    "برنامج-الأدعية-والأذكار" => [ 5, nil ],
    "برنامج-أحاديث-الأحكام" => [ 6, 1 ],
    "برنامج-أحاديث-الأحكام-المستوى-الثاني" => [ 6, 2 ],
    "برنامج-فقه-الصيام" => [ 7, nil ],
    "برنامج-فقه-الحج" => [ 7, nil ]
  }.freeze

  def up
    add_column :programs, :track, :integer
    add_column :programs, :level, :integer

    # Places the durusalbadr.com programs that exist today; a database
    # without them (development, test) is left as it is.
    PLACEMENTS.each do |slug, (track, level)|
      execute "UPDATE programs SET track = #{track}, level = #{level || 'NULL'} WHERE slug = #{connection.quote(slug)}"
    end
  end

  def down
    remove_column :programs, :level
    remove_column :programs, :track
  end
end
