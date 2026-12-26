require 'json'

quote = 'Run the shortest relevant test before publishing a change.'
found = STDIN.read.include?(quote)
facts = found ? [{'id' => '1', 'exact_text' => quote, 'quote' => quote}] : []
puts JSON.generate('lessons' => facts.map { |fact| fact['exact_text'] }, 'proposals' => [], 'facts' => facts)
