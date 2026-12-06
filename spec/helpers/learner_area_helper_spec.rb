require "rails_helper"

RSpec.describe LearnerAreaHelper do
  describe "#lesson_title_repeats_matn?" do
    {
      [ "شرح القواعد الأربع (1)", "القواعد الأربع" ] => true,
      [ "شرح ثلاثة الأصول (12)", "ثلاثة الأصول وأدلتها" ] => true,
      [ "شرح كتاب الكبائر لشيخ الإسلام محمد بن عبد الوهاب ( 3 )", "كتاب الكبائر" ] => true,
      [ "شرح كتاب الكبائر لشيخ الإسلام محمد بن عبد الوهاب 40", "كتاب الكبائر" ] => true,
      [ " واجبنا نحو ما أمر الله", "واجبنا نحو ما أمرنا الله به" ] => true,
      [ "شرح كتاب التوحيد ١", "متن كتاب التوحيد" ] => true,
      [ "باب فضل التوحيد وما يكفر من الذنوب", "كتاب التوحيد" ] => false,
      [ "كتاب الطهارة", "كتاب التوحيد" ] => false
    }.each do |(lesson_title, matn_title), repeats|
      it "is #{repeats} for «#{lesson_title.strip}» under «#{matn_title}»" do
        expect(helper.lesson_title_repeats_matn?(lesson_title, matn_title)).to be(repeats)
      end
    end
  end
end
