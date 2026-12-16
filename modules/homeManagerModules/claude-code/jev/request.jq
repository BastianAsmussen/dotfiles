{
  model: $model,
  input: $state,
  questions: [
    {
      id: "q",
      type: "choice",
      instructions: $question,
      choices: [
        $ARGS.positional[]
        | capture("^(?<value>[^=]+)=(?<description>.*)$") // error("not value=description: \(.)")
      ]
    }
  ]
}
